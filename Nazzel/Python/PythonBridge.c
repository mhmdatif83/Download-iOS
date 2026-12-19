// The embedded interpreter, configured the way CPython's own iOS testbed does it
// (Apple/testbed/TestbedTests/TestbedTests.m), then kept running so Swift can
// call into the engine from any thread.

#include <Python/Python.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "PythonBridge.h"

static PyObject *nz_call = NULL;

static char *nz_status_error(const char *what, PyStatus status) {
    char buf[1024];
    snprintf(buf, sizeof buf, "%s: %s", what, status.err_msg ? status.err_msg : "unknown error");
    return strdup(buf);
}

/// The current Python exception as text; clears it.
static char *nz_exception_text(void) {
    PyObject *exc = PyErr_GetRaisedException();
    if (!exc) return strdup("unknown Python error");
    PyErr_DisplayException(exc);  // the traceback goes to the system log
    PyObject *text = PyObject_Str(exc);
    const char *c = text ? PyUnicode_AsUTF8(text) : NULL;
    char *out = strdup(c ? c : "unprintable Python error");
    Py_XDECREF(text);
    Py_DECREF(exc);
    PyErr_Clear();
    return out;
}

static char *nz_json_error(const char *message) {
    size_t n = strlen(message);
    char *buf = malloc(n * 6 + 64);
    char *p = buf;
    p += sprintf(p, "{\"ok\":false,\"code\":\"python\",\"error\":\"");
    for (const unsigned char *s = (const unsigned char *)message; *s; s++) {
        if (*s == '"' || *s == '\\') {
            *p++ = '\\';
            *p++ = (char)*s;
        } else if (*s < 0x20) {
            p += sprintf(p, "\\u%04x", *s);
        } else {
            *p++ = (char)*s;
        }
    }
    strcpy(p, "\"}");
    return buf;
}

char *nz_python_start(const char *resource_path) {
    if (nz_call) return NULL;

    PyStatus status;
    PyPreConfig preconfig;
    PyConfig config;
    wchar_t *wide;
    char path[4096];

    setenv("NO_COLOR", "1", 1);
    setenv("PYTHON_COLORS", "0", 1);

    PyPreConfig_InitIsolatedConfig(&preconfig);
    PyConfig_InitIsolatedConfig(&config);
    preconfig.utf8_mode = 1;
    config.use_system_logger = 1;
    config.buffered_stdio = 0;
    config.write_bytecode = 0;
    config.install_signal_handlers = 1;

    status = Py_PreInitialize(&preconfig);
    if (PyStatus_Exception(status)) {
        PyConfig_Clear(&config);
        return nz_status_error("Python pre-initialization failed", status);
    }

    snprintf(path, sizeof path, "%s/python", resource_path);
    wide = Py_DecodeLocale(path, NULL);
    status = PyConfig_SetString(&config, &config.home, wide);
    PyMem_RawFree(wide);
    if (PyStatus_Exception(status)) {
        PyConfig_Clear(&config);
        return nz_status_error("Setting the Python home failed", status);
    }

    status = PyConfig_Read(&config);
    if (PyStatus_Exception(status)) {
        PyConfig_Clear(&config);
        return nz_status_error("Reading the Python configuration failed", status);
    }

    snprintf(path, sizeof path, "%s/app", resource_path);
    wide = Py_DecodeLocale(path, NULL);
    status = PyWideStringList_Insert(&config.module_search_paths, 0, wide);
    PyMem_RawFree(wide);
    if (PyStatus_Exception(status)) {
        PyConfig_Clear(&config);
        return nz_status_error("Adding the app folder to sys.path failed", status);
    }

    status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) {
        return nz_status_error("Python initialization failed", status);
    }

    // The path list above is recomputed during start-up on current Pythons,
    // so put the app folder on sys.path now that the interpreter is running.
    snprintf(path, sizeof path, "%s/app", resource_path);
    PyObject *sys_path = PySys_GetObject("path");
    PyObject *app_dir = PyUnicode_FromString(path);
    if (sys_path && app_dir && PySequence_Contains(sys_path, app_dir) == 0) {
        PyList_Insert(sys_path, 0, app_dir);
    }
    Py_XDECREF(app_dir);

    PyObject *module = PyImport_ImportModule("nazzel_engine");
    if (!module) {
        char *text = nz_exception_text();
        char *out = malloc(strlen(text) + 64);
        sprintf(out, "Importing the download engine failed: %s", text);
        free(text);
        PyEval_SaveThread();
        return out;
    }
    nz_call = PyObject_GetAttrString(module, "call");
    Py_DECREF(module);
    if (!nz_call) {
        char *text = nz_exception_text();
        PyEval_SaveThread();
        return text;
    }

    // Let go of the interpreter lock: every call takes it on its own thread.
    PyEval_SaveThread();
    return NULL;
}

char *nz_python_call(const char *name, const char *json) {
    if (!nz_call) return nz_json_error("Python is not running");
    PyGILState_STATE gil = PyGILState_Ensure();
    char *out = NULL;
    PyObject *result = PyObject_CallFunction(nz_call, "ss", name, json);
    if (result) {
        const char *text = PyUnicode_AsUTF8(result);
        out = strdup(text ? text : "{}");
        Py_DECREF(result);
    } else {
        char *text = nz_exception_text();
        out = nz_json_error(text);
        free(text);
    }
    PyGILState_Release(gil);
    return out;
}

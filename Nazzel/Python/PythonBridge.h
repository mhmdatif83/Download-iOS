#ifndef PythonBridge_h
#define PythonBridge_h

/// Starts the embedded Python once and imports the engine.
/// Returns NULL on success, or an error message the caller must free().
char *nz_python_start(const char *resource_path);

/// Calls nazzel_engine.call(name, json) and returns its JSON reply.
/// Safe from any thread. The caller must free() the result.
char *nz_python_call(const char *name, const char *json);

#endif

"""YouTube's JavaScript challenges, solved inside the app.

yt-dlp solves YouTube's "n" and signature challenges by running its EJS solver
script in an outside JavaScript runtime (Deno, Node, Bun or QuickJS). An iPhone
app cannot start another program, but iOS ships JavaScriptCore, the engine
behind Safari, as a system framework with a plain C API. This provider hands
yt-dlp's own solver script to JavaScriptCore through ctypes, in this process.

Everything else - which script, its version and hash checks, the request and
response format - is yt-dlp's EJS base class, unchanged.

On a computer (for testing) the same script runs in Node instead.
"""
from __future__ import annotations

import ctypes
import json
import shutil
import subprocess
import sys
import threading

from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP
from yt_dlp.extractor.youtube.jsc.provider import (
    JsChallengeProviderError,
    register_preference,
    register_provider,
)
from yt_dlp.utils._jsruntime import JsRuntimeInfo

# console.log is how the solver hands back its answer; JavaScriptCore has no
# console, so a tiny one keeps the last line logged.
_PRELUDE = '''
var __nzOut = null;
var console = {
  log: function () { __nzOut = Array.prototype.join.call(arguments, " "); },
  info: function () {}, warn: function () {}, error: function () {}, debug: function () {}
};
'''


class _JavaScriptCore:
    """The handful of JavaScriptCore C functions the solver needs."""

    _lock = threading.Lock()
    _lib = None

    @classmethod
    def lib(cls):
        if cls._lib is None:
            lib = ctypes.CDLL('/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore')
            vp = ctypes.c_void_p
            lib.JSGlobalContextCreate.restype = vp
            lib.JSGlobalContextCreate.argtypes = [vp]
            lib.JSGlobalContextRelease.argtypes = [vp]
            lib.JSStringCreateWithUTF8CString.restype = vp
            lib.JSStringCreateWithUTF8CString.argtypes = [ctypes.c_char_p]
            lib.JSStringRelease.argtypes = [vp]
            lib.JSEvaluateScript.restype = vp
            lib.JSEvaluateScript.argtypes = [vp, vp, vp, vp, ctypes.c_int, ctypes.POINTER(vp)]
            lib.JSValueToStringCopy.restype = vp
            lib.JSValueToStringCopy.argtypes = [vp, vp, ctypes.POINTER(vp)]
            lib.JSValueIsNull.restype = ctypes.c_bool
            lib.JSValueIsNull.argtypes = [vp, vp]
            lib.JSStringGetMaximumUTF8CStringSize.restype = ctypes.c_size_t
            lib.JSStringGetMaximumUTF8CStringSize.argtypes = [vp]
            lib.JSStringGetUTF8CString.restype = ctypes.c_size_t
            lib.JSStringGetUTF8CString.argtypes = [vp, ctypes.c_char_p, ctypes.c_size_t]
            cls._lib = lib
        return cls._lib

    @classmethod
    def _to_text(cls, lib, ctx, value):
        exc = ctypes.c_void_p()
        js_str = lib.JSValueToStringCopy(ctx, value, ctypes.byref(exc))
        if not js_str:
            return None
        try:
            size = lib.JSStringGetMaximumUTF8CStringSize(js_str)
            buf = ctypes.create_string_buffer(size)
            lib.JSStringGetUTF8CString(js_str, buf, size)
            return buf.value.decode('utf-8', 'replace')
        finally:
            lib.JSStringRelease(js_str)

    @classmethod
    def evaluate(cls, code: str) -> str:
        lib = cls.lib()
        with cls._lock:
            ctx = lib.JSGlobalContextCreate(None)
            try:
                for script in (_PRELUDE + code, '__nzOut'):
                    source = lib.JSStringCreateWithUTF8CString(script.encode('utf-8'))
                    exc = ctypes.c_void_p()
                    try:
                        result = lib.JSEvaluateScript(ctx, source, None, None, 1, ctypes.byref(exc))
                    finally:
                        lib.JSStringRelease(source)
                    if exc.value:
                        raise JsChallengeProviderError(
                            f'JavaScriptCore error: {cls._to_text(lib, ctx, exc) or "unknown"}')
                if not result or lib.JSValueIsNull(ctx, result):
                    raise JsChallengeProviderError('The challenge solver returned nothing')
                return cls._to_text(lib, ctx, result) or ''
            finally:
                lib.JSGlobalContextRelease(ctx)


def _evaluate_with_node(code: str) -> str:
    node = shutil.which('node')
    if not node:
        raise JsChallengeProviderError('Node is needed to test this provider off iOS')
    proc = subprocess.run([node, '-'], input=code, capture_output=True, text=True, encoding='utf-8')
    if proc.returncode:
        raise JsChallengeProviderError(f'node failed: {proc.stderr.strip()[:500]}')
    return proc.stdout.strip().splitlines()[-1]


def evaluate(code: str) -> str:
    if sys.platform in ('ios', 'darwin'):
        return _JavaScriptCore.evaluate(code)
    return _evaluate_with_node(code)


@register_provider
class NazzelJavaScriptCoreJCP(EJSBaseJCP):
    PROVIDER_VERSION = '1.0.0'
    JS_RUNTIME_NAME = 'javascriptcore'
    BUG_REPORT_LOCATION = 'the Nazzel for iPhone project'
    # The parsed player is cached so the same player is not parsed twice; the
    # interpreter-only JavaScriptCore of an app makes the first parse slow.
    _ENABLE_PREPROCESSED_PLAYER_CACHE = True

    @property
    def runtime_info(self):
        return JsRuntimeInfo(name='javascriptcore', path='builtin', version='1', version_tuple=(1,))

    def is_available(self) -> bool:
        return self._available

    def _run_js_runtime(self, stdin: str, /) -> str:
        return evaluate(stdin)


@register_preference(NazzelJavaScriptCoreJCP)
def _preference(provider, requests) -> int:
    return 2000

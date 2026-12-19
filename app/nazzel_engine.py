"""Nazzel's download engine on iPhone: yt-dlp, driven from Swift.

Swift calls the functions at the bottom with one JSON string and gets one JSON
string back. Everything runs in this process; there is no ffmpeg on iPhone, so
formats are chosen that iOS can play and that Swift can join with AVFoundation:

- a single file with picture and sound (progressive), or
- an H.264/HEVC MP4 picture-only stream plus an AAC (M4A) sound-only stream,
  downloaded separately and joined by Swift without re-encoding.

Audio-only is an M4A stream as served, or the sound taken out of a video by
Swift when the site has no separate audio.
"""
from __future__ import annotations

import copy
import json
import os
import re
import threading
import traceback

import yt_dlp
from yt_dlp.utils import DownloadCancelled

import nazzel_jsc  # noqa: F401  registers the JavaScriptCore challenge solver

_STATE = {'data_dir': None, 'cache_dir': None}
_JOBS: dict[str, dict] = {}
_LOCK = threading.Lock()

_PLAYABLE_VIDEO = ('avc1', 'avc3', 'h264', 'hvc1', 'hev1', 'h265', 'hevc', 'bytevc1')
_PLAYABLE_AUDIO = ('mp4a', 'aac')
_PLAYABLE_EXT = ('mp4', 'm4v', 'mov')


# ---------- helpers ----------

def _cookie_file():
    if not _STATE['data_dir']:
        return None
    path = os.path.join(_STATE['data_dir'], 'cookies.txt')
    return path if os.path.isfile(path) and os.path.getsize(path) > 0 else None


class _Log:
    """Keeps yt-dlp's own words, so a failure can say what really happened."""

    def __init__(self):
        self.lines = []

    def _keep(self, msg):
        self.lines.append(str(msg))
        del self.lines[:-40]

    def debug(self, msg):
        if not msg.startswith('[debug] '):
            self._keep(msg)

    def info(self, msg):
        self._keep(msg)

    def warning(self, msg):
        self._keep(f'WARNING: {msg}')

    def error(self, msg):
        self._keep(msg)


def _base_opts(log, extra=None):
    opts = {
        'logger': log,
        'quiet': True,
        'no_warnings': False,
        'noprogress': True,
        'noplaylist': True,
        'socket_timeout': 25,
        'retries': 10,
        'fragment_retries': 10,
        'extractor_retries': 3,
        'concurrent_fragment_downloads': 4,
        'http_chunk_size': 10 * 1024 * 1024,
        'continuedl': True,
        'overwrites': False,
        'cachedir': _STATE['cache_dir'] or False,
        'remote_components': {'ejs:github'},
        'format': 'all',
    }
    cookies = _cookie_file()
    if cookies:
        opts['cookiefile'] = cookies
    if extra:
        opts.update(extra)
    return opts


def _protocol_ok(fmt, allow_hls=False):
    proto = (fmt.get('protocol') or 'https').split('+')[0]
    if proto in ('http', 'https'):
        return True
    return allow_hls and proto == 'm3u8_native'


def _vcodec(fmt):
    return (fmt.get('vcodec') or '').lower()


def _acodec(fmt):
    return (fmt.get('acodec') or '').lower()


def _has_video(fmt):
    v = _vcodec(fmt)
    if v:
        return v != 'none'
    # Unknown codec: a size or an MP4 container says picture.
    return bool(fmt.get('height') or fmt.get('width')) or ((fmt.get('ext') or '') in _PLAYABLE_EXT and not fmt.get('abr'))


def _has_audio(fmt):
    a = _acodec(fmt)
    if a == 'none':
        return False
    return True if a else fmt.get('acodec') is None


def _video_playable(fmt):
    v = _vcodec(fmt)
    if v and v != 'none':
        return v.startswith(_PLAYABLE_VIDEO)
    return (fmt.get('ext') or '') in _PLAYABLE_EXT


def _audio_playable(fmt):
    a = _acodec(fmt)
    if a and a != 'none':
        return a.startswith(_PLAYABLE_AUDIO)
    return (fmt.get('ext') or '') in ('m4a', 'mp4', 'aac')


def _size(fmt, duration=None):
    size = fmt.get('filesize') or fmt.get('filesize_approx')
    if not size and duration and fmt.get('tbr'):
        size = int(fmt['tbr'] * 1000 / 8 * duration)
    return size


def _rate(fmt):
    return fmt.get('tbr') or fmt.get('vbr') or fmt.get('abr') or 0


def _build_options(info):
    formats = [f for f in (info.get('formats') or [info]) if f.get('url') or f.get('fragments')]
    duration = info.get('duration')

    media = [f for f in formats if _has_video(f) or _vcodec(f) == 'none']
    if not media or info.get('direct') and not any(_has_video(f) or _acodec(f) not in ('', 'none') for f in formats):
        fmt = formats[-1] if formats else info
        ext = _url_ext(info.get('webpage_url') or fmt.get('url')) or fmt.get('ext') or ''
        return [{
            'key': 'file', 'kind': 'file', 'label': (ext if ext and ext != 'unknown_video' else 'file').upper(),
            'height': None, 'size': _size(fmt, duration), 'video': fmt.get('format_id'), 'audio': None,
            'merge': False, 'extract_audio': False,
        }]

    audio_only = [f for f in formats if _vcodec(f) == 'none' and _has_audio(f) and _protocol_ok(f)]
    # Stereo first (a 5.1 track is bigger and plays as stereo on a phone anyway),
    # the original language before dubbed or "drc" variants, then quality.
    m4a = sorted([f for f in audio_only if _audio_playable(f)], key=lambda f: (
        (f.get('audio_channels') or 2) <= 2,
        f.get('language_preference', 0) >= 0 and 'drc' not in str(f.get('format_id')),
        _rate(f)), reverse=True)
    best_audio = m4a[0] if m4a else None

    progressive = [f for f in formats if _has_video(f) and _has_audio(f) and _video_playable(f) and _protocol_ok(f)]
    video_only = [f for f in formats if _has_video(f) and not _has_audio(f) and _video_playable(f) and _protocol_ok(f)]
    if not any(_has_audio(f) for f in formats):
        # A post with no sound anywhere (a silent reel): the picture is all there is.
        progressive, video_only = video_only, []

    by_height: dict[int, dict] = {}
    for f in progressive:
        h = f.get('height') or 0
        cur = by_height.get(h)
        if not cur or cur['merge'] or _rate(f) > cur['_rate']:
            by_height[h] = {'video': f.get('format_id'), 'audio': None, 'merge': False, '_rate': _rate(f),
                            'size': _size(f, duration), 'height': h}
    if best_audio:
        for f in video_only:
            h = f.get('height') or 0
            cur = by_height.get(h)
            # A joined pair wins over a progressive file of the same height only
            # when it is clearly better: progressive files are often the low one.
            if cur and not cur['merge'] and cur['_rate'] >= _rate(f) * 0.8:
                continue
            if cur and cur['merge'] and _rate(f) <= cur['_rate']:
                continue
            vs, as_ = _size(f, duration), _size(best_audio, duration)
            by_height[h] = {'video': f.get('format_id'), 'audio': best_audio.get('format_id'), 'merge': True,
                            '_rate': _rate(f), 'size': (vs + as_) if vs and as_ else None, 'height': h}

    if len(by_height) > 1:
        by_height.pop(0, None)  # a stream of unknown size beside sized ones is a duplicate
    options = []
    for h in sorted(by_height, reverse=True)[:7]:
        o = by_height[h]
        options.append({
            'key': f'h{h}' if h else 'video', 'kind': 'video', 'label': f'{h}p' if h else 'MP4',
            'height': h or None, 'size': o['size'], 'video': o['video'], 'audio': o['audio'],
            'merge': o['merge'], 'extract_audio': False,
        })

    if best_audio:
        options.append({
            'key': 'audio', 'kind': 'audio', 'label': 'M4A', 'height': None,
            'size': _size(best_audio, duration), 'video': best_audio.get('format_id'), 'audio': None,
            'merge': False, 'extract_audio': False, 'abr': best_audio.get('abr'),
        })
    elif options and any(_has_audio(f) for f in formats):
        smallest = min((o for o in options if not o['merge']), key=lambda o: o['height'] or 10**6, default=None)
        if smallest:
            options.append({**smallest, 'key': 'audio', 'kind': 'audio', 'label': 'M4A', 'extract_audio': True})

    if not options:
        # Nothing the iPhone can join or play directly: take the best single
        # file the site offers, HLS included, as it comes.
        singles = [f for f in formats if _has_video(f) and _has_audio(f) and _protocol_ok(f, allow_hls=True)]
        singles.sort(key=lambda f: ((f.get('height') or 0), _rate(f)), reverse=True)
        if singles:
            f = singles[0]
            options.append({
                'key': 'best', 'kind': 'video', 'label': f"{f['height']}p" if f.get('height') else (f.get('ext') or 'video').upper(),
                'height': f.get('height'), 'size': _size(f, duration), 'video': f.get('format_id'),
                'audio': None, 'merge': False, 'extract_audio': False,
            })
    return options


def _pick(options, choice):
    if not options:
        return None
    for o in options:
        if o['key'] == choice:
            return o
    videos = [o for o in options if o['kind'] == 'video']
    if choice == 'audio':
        return next((o for o in options if o['kind'] == 'audio'), videos[-1] if videos else options[0])
    m = re.fullmatch(r'h(\d+)', choice or '')
    if m and videos:
        cap = int(m.group(1))
        fit = [o for o in videos if (o['height'] or 0) <= cap]
        return fit[0] if fit else videos[-1]
    return videos[0] if videos else options[0]


def _classify(text):
    t = text.lower()
    if 'unsupported url' in t:
        return 'unsupported'
    if any(k in t for k in ('sign in', 'login', 'log in', 'cookies', 'private', 'members-only',
                            'confirm your age', 'age-restricted', 'rate-limit', 'not a bot')):
        return 'login'
    if 'geo' in t and 'restrict' in t or 'not available in your country' in t:
        return 'geo'
    if 'http error 404' in t or 'does not exist' in t or 'has been removed' in t or 'unavailable' in t:
        return 'unavailable'
    if any(k in t for k in ('timed out', 'urlopen error', 'connection', 'network', 'name resolution', 'ssl')):
        return 'network'
    return 'other'


def _error(exc, log):
    text = str(exc) or exc.__class__.__name__
    text = re.sub(r'^ERROR:\s*', '', text)
    text = re.sub(r'\x1b\[[0-9;]*m', '', text)
    return {'ok': False, 'error': text[:600], 'code': _classify(text), 'log': log.lines[-12:]}


def _url_name(url):
    from urllib.parse import unquote, urlparse
    try:
        return unquote(urlparse(url).path.rstrip('/').rsplit('/', 1)[-1]) or None
    except ValueError:
        return None


def _url_ext(url):
    name = _url_name(url) or ''
    return name.rsplit('.', 1)[-1].lower() if '.' in name else None


def _host(url):
    m = re.match(r'https?://([^/]+)', url or '')
    return re.sub(r'^www\.', '', m.group(1)) if m else ''


# ---------- the API Swift calls ----------

def init(arg):
    _STATE['data_dir'] = arg.get('data_dir')
    _STATE['cache_dir'] = arg.get('cache_dir')
    for key in ('data_dir', 'cache_dir'):
        if _STATE[key]:
            os.makedirs(_STATE[key], exist_ok=True)
    try:
        import certifi
        os.environ.setdefault('SSL_CERT_FILE', certifi.where())
    except ImportError:
        pass
    return {'ok': True, 'yt_dlp': yt_dlp.version.__version__}


def probe(arg):
    url = arg['url']
    log = _Log()
    try:
        with yt_dlp.YoutubeDL(_base_opts(log, {'extract_flat': 'in_playlist'})) as ydl:
            info = ydl.extract_info(url, download=False)
            if info.get('_type') == 'playlist' or info.get('entries') is not None:
                entries = []
                for index, e in enumerate(info.get('entries') or [], start=1):
                    if not e:
                        continue
                    # A flat entry points at its own page; a full one (an Instagram
                    # carousel item) is fetched again through the list by its number.
                    entry_url = None
                    if e.get('_type') in ('url', 'url_transparent'):
                        entry_url = e.get('url') or e.get('webpage_url')
                        if e.get('ie_key') == 'Youtube' and e.get('id') and not str(entry_url).startswith('http'):
                            entry_url = f"https://www.youtube.com/watch?v={e['id']}"
                    entries.append({'url': entry_url, 'item': index,
                                    'title': e.get('title') or e.get('id') or f'#{index}',
                                    'duration': e.get('duration'), 'id': e.get('id'),
                                    'thumbnail': e.get('thumbnail') or (e.get('thumbnails') or [{}])[-1].get('url')})
                    if len(entries) >= 1000:
                        break
                return {'ok': True, 'type': 'playlist', 'title': info.get('title') or 'Playlist',
                        'uploader': info.get('uploader') or info.get('channel'),
                        'count': info.get('playlist_count') or len(entries), 'entries': entries,
                        'extractor': info.get('extractor_key') or info.get('extractor'), 'host': _host(url)}
            options = _build_options(info)
            if not options:
                return {'ok': False, 'code': 'noformat', 'log': log.lines[-12:],
                        'error': 'This video has no format the iPhone can save without ffmpeg.'}
            return {
                'ok': True, 'type': 'video', 'id': info.get('id'), 'title': info.get('title') or info.get('id'),
                'uploader': info.get('uploader') or info.get('channel') or info.get('creator'),
                'duration': info.get('duration'), 'thumbnail': info.get('thumbnail'),
                'extractor': info.get('extractor_key') or info.get('extractor'),
                'direct': bool(info.get('direct')) or options[0]['kind'] == 'file',
                'host': _host(info.get('webpage_url') or url),
                'webpage_url': info.get('webpage_url') or url, 'options': options,
            }
    except Exception as exc:  # noqa: BLE001 - every failure goes back to Swift as text
        return _error(exc, log)


def download(arg):
    job_id, url, out_dir = arg['job_id'], arg['url'], arg['out_dir']
    choice = arg.get('choice') or 'best'
    os.makedirs(out_dir, exist_ok=True)
    state = {'status': 'extracting', 'cancel': False, 'done': 0, 'part_done': 0, 'part_total': None,
             'total': None, 'speed': None, 'eta': None, 'part': 0, 'parts': 1, 'files': []}
    with _LOCK:
        _JOBS[job_id] = state
    log = _Log()

    def hook(d):
        if state['cancel']:
            raise DownloadCancelled('canceled')
        if d['status'] == 'downloading':
            state['status'] = 'downloading'
            state['part_done'] = d.get('downloaded_bytes') or 0
            state['part_total'] = d.get('total_bytes') or d.get('total_bytes_estimate')
            state['speed'] = d.get('speed')
            state['eta'] = d.get('eta')
        elif d['status'] == 'finished':
            state['done'] += d.get('total_bytes') or d.get('downloaded_bytes') or state['part_done']
            state['part_done'] = 0
            state['part_total'] = None

    try:
        item = arg.get('item')
        extra = {'noplaylist': False, 'playlist_items': str(item)} if item else None
        with yt_dlp.YoutubeDL(_base_opts(log, extra)) as ydl:
            info = ydl.extract_info(url, download=False)
        if info.get('_type') == 'playlist' or info.get('entries') is not None:
            entries = [e for e in (info.get('entries') or []) if e]
            if not entries:
                return {'ok': False, 'code': 'unavailable', 'error': 'That item is no longer in the list.'}
            info = entries[0]
        option = _pick(_build_options(info), choice)
        if not option:
            return {'ok': False, 'code': 'noformat', 'error': 'No format the iPhone can save without ffmpeg.'}
        parts = [('video' if option['kind'] != 'audio' or option['extract_audio'] else 'audio', option['video'])]
        if option['merge']:
            parts.append(('audio', option['audio']))
        state['parts'] = len(parts)
        state['total'] = option.get('size')
        state['status'] = 'downloading'

        files = []
        for index, (role, format_id) in enumerate(parts):
            state['part'] = index
            template = os.path.join(out_dir, f'{job_id}.p{index}.%(ext)s')
            opts = _base_opts(log, {'format': format_id, 'outtmpl': {'default': template}, 'progress_hooks': [hook]})
            with yt_dlp.YoutubeDL(opts) as ydl:
                result = ydl.process_ie_result(copy.deepcopy(info), download=True)
                path = (result.get('requested_downloads') or [{}])[0].get('filepath') or result.get('filepath')
                if not path:
                    path = ydl.prepare_filename(result)
            if not path or not os.path.isfile(path):
                raise RuntimeError(f'yt-dlp reported no file for format {format_id}')
            files.append({'path': path, 'role': 'file' if option['kind'] == 'file' else role,
                          'ext': os.path.splitext(path)[1].lstrip('.')})
        state['status'] = 'finished'
        name = _url_name(info.get('webpage_url') or url) if option['kind'] == 'file' else None
        return {'ok': True, 'files': files, 'title': info.get('title') or info.get('id') or 'download', 'name': name,
                'merge': option['merge'], 'extract_audio': option['extract_audio'], 'kind': option['kind'],
                'label': option['label'], 'thumbnail': info.get('thumbnail'),
                'uploader': info.get('uploader') or info.get('channel')}
    except DownloadCancelled:
        return {'ok': False, 'code': 'canceled', 'error': 'canceled'}
    except Exception as exc:  # noqa: BLE001
        if state['cancel']:
            return {'ok': False, 'code': 'canceled', 'error': 'canceled'}
        result = _error(exc, log)
        result['trace'] = traceback.format_exc()[-1500:]
        return result
    finally:
        state['status'] = 'stopped' if state['status'] != 'finished' else 'finished'


def progress(arg):
    state = _JOBS.get(arg['job_id'])
    if not state:
        return {'ok': False}
    total = state['total']
    done = state['done'] + state['part_done']
    if state['parts'] == 1 and state['part_total']:
        total = state['part_total']
    elif total and done > total:
        total = None
    return {'ok': True, 'status': state['status'], 'downloaded': done, 'total': total,
            'speed': state['speed'], 'eta': state['eta'], 'part': state['part'], 'parts': state['parts']}


def cancel(arg):
    state = _JOBS.get(arg['job_id'])
    if state:
        state['cancel'] = True
    return {'ok': True}


def forget(arg):
    with _LOCK:
        _JOBS.pop(arg['job_id'], None)
    return {'ok': True}


def selftest_js(arg):
    """Runs a line of JavaScript through the challenge solver's engine."""
    return {'ok': True, 'out': nazzel_jsc.evaluate(arg.get('code') or 'console.log(JSON.stringify({sum: 1 + 2}))')}


def selftest_solver(arg):
    """Solves one of yt-dlp's recorded YouTube challenges with the in-app engine.

    The player file is fetched from YouTube's static server, which answers
    anyone; the expected answers come from yt-dlp's own tests.
    """
    import time
    from yt_dlp.extractor.youtube.jsc.provider import (
        JsChallengeProviderResponse, JsChallengeRequest, JsChallengeResponse, JsChallengeType,
        NChallengeInput, NChallengeOutput, SigChallengeInput, SigChallengeOutput)

    class Quiet:
        def trace(self, m): pass
        def debug(self, m, *, once=False): pass
        def info(self, m, *, once=False): pass
        def warning(self, m, *, once=False): log.warning(m)
        def error(self, m, cause=None): log.error(m)

    log = _Log()
    url = 'https://www.youtube.com/s/player/3661b2b3/tv-player-ias.vflset/tv-player-ias.js'
    sig = lambda h: bytes.fromhex(h).decode()
    sig_in = sig('000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F202122232425262728292A2B2C2D2E2F'
                 '303132333435363738393A3B3C3D3E3F404142434445464748494A4B4C4D4E4F505152535455565758595A5B5C5D5E5F'
                 '606162636465666768696A')
    sig_out = sig('696867666564636261605F5E5D5C5B5A595857565554535251504F4E4D4C4B4A494847464544434241403F3E3D023B'
                  '3A393837363534333231302F2E2D2C2B2A292827262524232221201F1E1D1C1B1A191817161514131211100F0E0D0C0B'
                  '0A0908070605')
    cases = [
        (JsChallengeType.N, NChallengeInput, NChallengeOutput, {'rYKKd90cGmViBQaX': 'tgcTVQWa8TJ'}),
        (JsChallengeType.SIG, SigChallengeInput, SigChallengeOutput, {sig_in: sig_out}),
    ]
    try:
        with yt_dlp.YoutubeDL(_base_opts(log)) as ydl:
            ie = ydl.get_info_extractor('Youtube')
            jcp = nazzel_jsc.NazzelJavaScriptCoreJCP(ie, Quiet(), None)
            requests = [JsChallengeRequest(kind, inp(url, list(values)), '3661b2b3') for kind, inp, _, values in cases]
            expected = [JsChallengeProviderResponse(r, JsChallengeResponse(kind, out(values)))
                        for r, (kind, _, out, values) in zip(requests, cases)]
            started = time.time()
            got = list(jcp.bulk_solve(requests))
            seconds = round(time.time() - started, 1)
        return {'ok': got == expected, 'seconds': seconds,
                'error': None if got == expected else f'unexpected answers: {got!r}'[:500], 'log': log.lines[-8:]}
    except Exception as exc:  # noqa: BLE001
        return _error(exc, log)


def version(arg=None):
    return {'ok': True, 'yt_dlp': yt_dlp.version.__version__}


_API = {f.__name__: f for f in (init, probe, download, progress, cancel, forget, version, selftest_js, selftest_solver)}


def call(name, arg_json):
    """The one entry point Swift uses: name and JSON in, JSON out."""
    try:
        arg = json.loads(arg_json) if arg_json else {}
        result = _API[name](arg)
    except Exception as exc:  # noqa: BLE001
        result = {'ok': False, 'code': 'other', 'error': f'{exc.__class__.__name__}: {exc}',
                  'trace': traceback.format_exc()[-1500:]}
    return json.dumps(result, ensure_ascii=False)

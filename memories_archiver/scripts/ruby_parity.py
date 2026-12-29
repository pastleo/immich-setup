#!/usr/bin/env python3
"""Run with python3 memories_archiver/scripts/ruby_parity.py (Ruby, ExifTool, mix deps required).
Exit 1 = behavioral differences, 2 = harness/control failure. Never loads ops/.env.
"""
import base64
import json
import os
import shutil
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import urlsplit

ARCHIVE = Path(__file__).resolve().parents[1]
CHECK = 'ext_lib_exif_datetime/check-interactive-fix.rb'
SYNC = 'ext_lib_folder_albums/sync.rb'
TIFF = base64.b64decode('SUkqAAgAAAAKAAABBAABAAAAAQAAAAEBBAABAAAAAQAAAAIBAwADAAAAhgAAAAMBAwABAAAAAQAAAAYBAwABAAAAAgAAABEBBAABAAAAjAAAABUBAwABAAAAAwAAABYBBAABAAAAAQAAABcBBAABAAAAAwAAABwBAwABAAAAAQAAAAAAAAAIAAgACAAAAAA=')
# Keep actual date parsing, metadata edits, API client and marker code. Replace
# only the blocking terminal interaction and three-second presentation delay.
RUBY = '''require_relative './utils'
def sleep(*) = nil
def readline(prompt, default)
  puts "PARITY_PROMPT #{prompt.include?('date of album') ? 'album' : 'asset'}"
  default = '2024/03-02' if prompt.include?('date of album')
  raise 'unplanned rebuild' if prompt.include?('rebuild')
  default
end
load ARGV.fetch(0)'''
ELIXIR = '''alias MemoriesArchiver.{Check,Sync}
a = System.fetch_env!("ALBUM")
if System.fetch_env!("TASK") == "check" do
  s = Enum.reduce_while(1..8, Check.start(a), fn _, s ->
    case s.kind do
      :album_date -> IO.puts("PARITY_PROMPT album"); {:cont, Check.answer(s,"2024/03-02")}
      :asset_datetime -> IO.puts("PARITY_PROMPT asset"); {:cont, Check.answer(s,"")}
      _ -> {:halt,s}
    end
  end)
  IO.puts("PARITY_STATUS #{s.status}")
else
  {:ok,_} = Application.ensure_all_started(:req)
  case Sync.run(a, fn _ -> :ok end) do
    {:ok,_} -> IO.puts("PARITY_STATUS done")
    {:error,r} -> IO.puts("PARITY_STATUS #{r}")
  end
end'''


def run(args, cwd, env):
    result = subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True, timeout=45)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    return result.stdout


class API(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle_api(self):
        s = self.server
        path = urlsplit(self.path).path
        body = json.loads(self.rfile.read(int(self.headers.get('Content-Length', 0))) or '{}')
        asset = lambda i, p: {'id': i, 'originalPath': p}
        exact = asset('one', s.file)
        mode = s.mode
        if self.headers.get('x-api-key') != 'synthetic-only':
            self.send_error(403); return
        if path == '/api/albums' and self.command == 'GET':
            out = [{'albumName': s.album, 'id': i} for i in (['a', 'b'] if mode == 'duplicate-album' else ['a'])]
        elif path == '/api/search/metadata' and 'albumIds' in body:
            out = {'assets': {'items': [{'id': i} for i in sorted(s.members)], 'nextPage': None}}
        elif path == '/api/search/metadata' and body.get('originalPath') == s.file and body.get('visibility') == 'timeline':
            items = {'missing-index': [], 'fuzzy-first': [asset('other', s.file+'.old'), exact],
                     'duplicate-asset': [exact, asset('two', s.file)]}.get(mode, [exact])
            out = {'assets': {'items': items, 'nextPage': None}}
        elif path.startswith('/api/assets/') and self.command == 'GET':
            i = path.split('/')[-1]
            out = asset(i, {'one': s.file, 'old': '/external/old.tif', 'neighbor': '/external-old/file.tif'}[i])
        elif path == '/api/albums/a/assets' and self.command in ('PUT','DELETE'):
            ids = body['ids']
            if self.command == 'PUT' and mode != 'failed-add':
                s.members.update(ids)
            elif self.command == 'DELETE':
                s.members.difference_update(ids)
            out = [{'id': 'wrong' if mode == 'wrong-result-id' else i,
                    'success': not (self.command == 'PUT' and mode == 'failed-add')} for i in ids]
        else:
            s.unexpected.append((self.command, path, body)); self.send_error(404); return
        data = json.dumps(out).encode()
        self.send_response(200); self.send_header('Content-Type','application/json')
        self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_DELETE = handle_api


def observation(tmp, task, mode, impl):
    root = tmp/'media'
    album = {'epoch': '1970/01-01', 'calendar-overflow': '2024/02-31'}.get(mode, '2024/02-29')
    folder = root/album
    folder.mkdir(parents=True)
    file = folder/'one.tif'
    file.write_bytes(TIFF)
    env = {k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','LANG','LD_LIBRARY_PATH','GEM_HOME','GEM_PATH','RUBYLIB','PERL5LIB','ASDF_DATA_DIR')}
    env.update(TZ='UTC', MIX_ENV='test', ERL_FLAGS='+S 2:2', MEMORIES=str(root), ALBUM=str(folder), TASK=task,
               EXTERNAL_LIBRARY_HOST_PATH=str(root), EXTERNAL_LIBRARY_CONTAINER_PATH='/external',
               EXTERNAL_LIBRARY_ALBUM_LEVEL='2', EXTERNAL_LIBRARY_ALBUM_DATE_STRFTIME='%Y/%m-%d',
               EXTERNAL_LIBRARY_ALBUM_DATE_REGEX=r'(?<year>\d{4})/(?<month>\d{2})-(?<day>\d{2})', IMMICH_KEY='synthetic-only')
    dates = {'in-window': '2024:02:29 10:11:12', 'lower-bound': '2023:12:01 00:00:00',
             'upper-bound': '2024:05:29 00:00:00', 'outlier': '2001:01:01 12:01:02'}
    if mode in dates:
        run(['exiftool', '-overwrite_original', '-DateTimeOriginal='+dates[mode],
             '-CreateDate=2024:02:29 03:04:05', str(file)], tmp, env)
    ops = tmp/'ops'
    script = CHECK if task == 'check' else SYNC
    for name in ('utils.rb','immich-client/lib.rb',script):
        (ops/name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ARCHIVE.parent/'ops'/name, ops/name)
    with HTTPServer(('127.0.0.1',0),API) as server:
        server.mode, server.album, server.file = mode, album, '/external/'+album+'/one.tif'
        server.members = set({'missing-index':['one'], 'prefix-neighbor':['neighbor'], 'failed-add':['old'], 'normal':['old']}.get(mode, []))
        server.unexpected = []
        env['IMMICH_SERVER'] = env['IMMICH_URL'] = 'http://127.0.0.1:'+str(server.server_port)
        t = threading.Thread(target=server.serve_forever, kwargs={'poll_interval':0.02}, daemon=True); t.start()
        try:
            if impl == 'Ruby':
                out = run(['ruby','-e',RUBY,script],ops,env)
                marker = (ops/script).with_name(('checked' if task=='check' else 'synced')+'-albums.txt')
                status = 'done' if album in marker.read_text().splitlines() else 'incomplete'
            else:
                out = run(['mix','run','--no-start','-e',ELIXIR],ARCHIVE,env)
                status, = [l.split()[1] for l in out.splitlines() if l.startswith('PARITY_STATUS ')]
        finally:
            server.shutdown(); t.join()
        if server.unexpected:
            raise RuntimeError(str(server.unexpected))
        if task == 'check':
            effect = ([l.split()[-1] for l in out.splitlines() if l.startswith('PARITY_PROMPT ')],
                      run(['exiftool','-s3','-DateTimeOriginal',str(file)],tmp,env).strip())
        else:
            effect = sorted(server.members)
        return status, effect


def main():
    differences = 0
    for task, cases in [('check', ['normal','in-window','lower-bound','upper-bound','outlier','epoch','calendar-overflow']),
                        ('sync', ['normal','fuzzy-first','duplicate-album','duplicate-asset','missing-index','prefix-neighbor','failed-add','wrong-result-id'])]:
        for case in cases:
            with tempfile.TemporaryDirectory(prefix='ruby-parity-') as d:
                a,b = [observation(Path(d)/impl,task,case,impl) for impl in ('Ruby','Elixir')]
            if case == 'normal':
                control = ('done', (['asset'], '2024:02:29 00:00:00') if task=='check' else ['one'])
                if a != control or b != control:
                    raise RuntimeError(f'{task} control failed: {a!r} / {b!r}')
            equal = (a[0]=='done',a[1]) == (b[0]=='done',b[1])
            print(f'{"MATCH" if equal else "DIFF "} {task}/{case}: Ruby={a!r}; Elixir={b!r}', flush=True)
            differences += not equal
    print(f'{differences} divergent cases')
    return int(bool(differences))


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except Exception as exc:
        print('HARNESS ERROR:', exc); raise SystemExit(2)

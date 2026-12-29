"""Isolated release smoke test; requires podman, Python requests, and a built image.
Run: python3 scripts/smoke-release.py localhost/memories-archiver:integrated
Uses loopback, generated media, and an in-memory fake Immich. Never reads site env.
"""
import base64, http.server, json, os, secrets, socket, subprocess, sys, tempfile, threading, time
from pathlib import Path
from html.parser import HTMLParser
import requests

ALBUM = '2024/02-29 Fixture'
FILE = 'one.tif'
TIFF = 'SUkqAAgAAAAKAAABBAABAAAAAQAAAAEBBAABAAAAAQAAAAIBAwADAAAAhgAAAAMBAwABAAAAAQAAAAYBAwABAAAAAgAAABEBBAABAAAAjAAAABUBAwABAAAAAwAAABYBBAABAAAAAQAAABcBBAABAAAAAwAAABwBAwABAAAAAQAAAAAAAAAIAAgACAAAAAA='
class Api(http.server.BaseHTTPRequestHandler):
    album = False
    member = False
    indexed = False
    scans = 0
    def log_message(self, *args): pass
    def handle_api(self):
        data = json.loads(self.rfile.read(int(self.headers.get('content-length', 0))) or '{}')
        path = self.path.removeprefix('/api')
        item = {'id':'asset','originalPath':f'/external/{ALBUM}/{FILE}'}
        if path == '/albums' and self.command == 'GET': out = [{'albumName':ALBUM,'id':'album'}] if Api.album else []
        elif path == '/albums' and self.command == 'POST': assert data['albumName']==ALBUM; Api.album=True; out={'id':'album'}
        elif path == '/libraries/fixture/scan': Api.scans+=1;out={}
        elif path == '/search/metadata' and not Api.indexed: out={'assets':{'items':[],'nextPage':None}}
        elif path == '/search/metadata': out={'assets':{'items':[item] if data.get('originalPath')==item['originalPath'] or Api.member else [],'nextPage':None}}
        elif path == '/albums/album/assets' and self.command=='PUT': assert data['ids']==['asset'];Api.member=True;out=[{'id':'asset','success':True}]
        else: self.send_error(404);return
        body=json.dumps(out).encode();self.send_response(200);self.send_header('Content-Type','application/json');self.end_headers();self.wfile.write(body)
    do_GET=do_POST=do_PUT=handle_api
class Inputs(HTMLParser):
    def __init__(self,html):super().__init__();self.values={};self.feed(html)
    def handle_starttag(self,tag,attrs):
        a=dict(attrs)
        if tag=='input' and 'name' in a:self.values[a['name']]=a.get('value','')
def main():
    image=sys.argv[1];api=http.server.ThreadingHTTPServer(('127.0.0.1',0),Api);threading.Thread(target=api.serve_forever,daemon=True).start()
    sock=socket.socket();sock.bind(('127.0.0.1',0));port=sock.getsockname()[1];sock.close()
    url=f'http://127.0.0.1:{port}';name='memories-smoke-'+secrets.token_hex(6)
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)/'media';album=root/ALBUM;album.mkdir(parents=True);file=album/FILE;file.write_bytes(base64.b64decode(TIFF));initial=file.read_bytes();database=Path(tmp)/'db';database.mkdir()
        env=dict(MEMORIES='/media',ARCHIVE_DB_PATH='/state/db',IMMICH_URL=f'http://127.0.0.1:{api.server_port}',IMMICH_KEY='fixture',LIBRARY_ID='fixture',ARCHIVE_PASSWORD=secrets.token_hex(16),SECRET_KEY_BASE=secrets.token_hex(64),PORT=str(port),ARCHIVE_BIND='127.0.0.1',ERL_FLAGS='+S 2:2')
        cmd=['podman','run','-d','--name',name,'--network=host','--userns=keep-id','--user',f'{os.getuid()}:{os.getgid()}','-v',f'{root}:/media:rw','-v',f'{database}:/state:rw']
        for k in env:cmd+=['-e',k]
        subprocess.run(cmd+[image],env=os.environ|env,check=True,stdout=subprocess.DEVNULL)
        try:
            s=requests.Session();s.trust_env=False
            for _ in range(100):
                try:
                    if s.get(url,timeout=1).status_code==401:break
                except requests.ConnectionError:pass
                time.sleep(.1)
            else:raise RuntimeError('Release did not start')
            s.auth=('leo',env['ARCHIVE_PASSWORD']);detail=url+'/albums/'+base64.urlsafe_b64encode(ALBUM.encode()).decode().rstrip('=')
            def get():r=s.get(detail,timeout=5);r.raise_for_status();return r.text
            def post(action,**extra):
                data=Inputs(get()).values; data.update(extra);r=s.post(detail+'/'+action,data=data,timeout=5);r.raise_for_status()
            def wait(text):
                for _ in range(100):
                    if text in get():return
                    time.sleep(.08)
                raise AssertionError('Missing: '+text)
            def scan():
                data=Inputs(get()).values
                result=s.post(url+'/scan',data=data,timeout=5);result.raise_for_status()
            scan();assert Api.scans==0
            post('check');wait('Review required');assert file.read_bytes()==initial;post('answer',answer='2024-02-29',offset='+08:00');wait('Capture date and time');post('answer',answer='2024-02-29T09:30',offset='+08:00');wait('EXIF check complete');assert file.read_bytes()!=initial
            post('sync');wait('No album changes');assert not Api.album and not Api.member
            scan();assert Api.scans==1
            Api.indexed=True
            post('sync');wait('1 added, 0 removed');post('sync');wait('0 added, 0 removed');assert Api.member
            home=s.get(url,timeout=5).text;assert 'EXIF: Checked' in home and 'Immich: Synced' in home
            file.write_bytes(initial)
            post('check');wait('Review required');assert 'EXIF: Not checked' in get()
            post('cancel');wait('Run Check first.');scan();assert Api.scans==1
            print('PASS: release auth, TIFF edit, scan gate, missing index, sync, resync, recheck and cancel (fixture API).')
        finally:subprocess.run(['podman','rm','-f',name],check=True,stdout=subprocess.DEVNULL);api.shutdown()
if __name__=='__main__':main()

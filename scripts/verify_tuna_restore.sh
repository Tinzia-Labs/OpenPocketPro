#!/bin/bash
# Run on Tuna CT2593 as root against a trusted, locally created service backup.
set -eu
umask 077
d=${1:?Pass the absolute path of the trusted Tuna backup directory}
case "$d" in
  /var/backups/openpocketpro-*) ;;
  *) echo "Expected a local OpenPocketPro backup." >&2; exit 2 ;;
esac
test -d "$d"
for archive in opt.tar.gz openpocketpro-data.tar.gz; do
  grep -Fq "  $d/$archive" "$d/SHA256SUMS"
done
sha256sum -c "$d/SHA256SUMS"
stage=$(mktemp -d /var/backups/restore-XXXXXX)
trap 'rm -rf -- "$stage"' EXIT
tar --no-same-owner -C "$stage" -xzf "$d/opt.tar.gz"
tar --no-same-owner -C "$stage" -xzf "$d/openpocketpro-data.tar.gz"
cd "$stage"/opt
export POCKET_DATA="$stage/var/lib/openpocketpro"
export POCKET_UPLOAD_KEY="$(openssl rand -hex 32)"
"$stage"/opt/venv/bin/python - <<'PY'
from lab import app
import hashlib,asyncio,secrets,time,httpx
assert str(app.ROOT).startswith("/var/backups/restore-")
with app.database() as db:
 assert db.execute("pragma integrity_check").fetchone()[0]=="ok"
 recs=db.execute("select id,bytes from recordings").fetchall()
 for key,size in recs:
    file=app.ROOT/key
    assert file.stat().st_size==size and hashlib.sha256(file.read_bytes()).hexdigest()==key
 sid=secrets.token_hex(32)
 db.execute("insert into sessions values(?,1,?,0,?)",(app.digest(sid),time.time()+90,time.time()))
 print('restored and hash verified',len(recs),'originals')
async def check():
 async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app.app),base_url="https://testserver",cookies={app.COOKIE:sid}) as c:
    for path in ('account','timeline','organizer','people','processing','voices'):
        r=await c.get('/api/'+path); assert r.status_code==200
    for key,_ in recs:
        r=await c.get('/api/recordings/'+key+'/audio',headers={"Range":"bytes=0-127"})
        assert r.status_code==206 and len(r.content)==128
    r=await c.post('/api/search',json={'q':'the'},headers={'X-Pocket':'1'})
    assert r.status_code==200 and r.json()['results']
    print('isolated restore API verified, search and audio ranges passed')
asyncio.run(check())
PY

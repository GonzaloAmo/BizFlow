import json, subprocess, urllib.request, time, datetime
from playwright.sync_api import sync_playwright, expect

GW = 'http://localhost:3200'
APP = 'http://localhost:5180'
import os
PSQL = ['psql', '-U', os.environ.get('PGUSER', 'postgres'), '-h', os.environ.get('PGHOST', '/tmp/pgt'), '-p', os.environ.get('PGPORT', '5499'), '-d', 'e2e', '-X', '-A', '-t', '-q']

def sql(q):
    r = subprocess.run(PSQL + ['-c', q], capture_output=True, text=True)
    if r.returncode: raise RuntimeError(r.stderr)
    return r.stdout.strip()

def mint(claims):
    req = urllib.request.Request(GW + '/__test/mint', data=json.dumps(claims).encode(), method='POST')
    return json.loads(urllib.request.urlopen(req).read())['token']

def user_token(uid, email):
    return mint({'sub': uid, 'role': 'authenticated', 'email': email})

def api(method, path, token=None, body=None, headers=None):
    h = {'Content-Type': 'application/json'}
    if token: h['Authorization'] = 'Bearer ' + token
    if headers: h.update(headers)
    req = urllib.request.Request(GW + path, data=json.dumps(body).encode() if body is not None else None, headers=h, method=method)
    try:
        r = urllib.request.urlopen(req)
        t = r.read().decode()
        return r.status, (json.loads(t) if t else None)
    except urllib.error.HTTPError as e:
        t = e.read().decode()
        try: return e.code, json.loads(t)
        except Exception: return e.code, t

def new_user(email):
    ex = sql(f"SELECT id FROM auth.users WHERE email='{email}' LIMIT 1")
    if ex: return ex
    return sql(f"INSERT INTO auth.users(email) VALUES ('{email}') RETURNING id").split('\n')[0]

def session_json(uid, email):
    tok = user_token(uid, email)
    exp = int(time.time()) + 3600
    return json.dumps({'access_token': tok, 'refresh_token': 'r', 'token_type': 'bearer', 'expires_in': 3600, 'expires_at': exp,
        'user': {'id': uid, 'aud': 'authenticated', 'role': 'authenticated', 'email': email, 'app_metadata': {}, 'user_metadata': {}, 'created_at': '2026-01-01T00:00:00Z'}})

results = []
def check(name, cond, detail=''):
    results.append((name, bool(cond)))
    print(('PASS ' if cond else 'FAIL ') + name + (f'  [{detail}]' if (detail and not cond) else ''))
    return cond

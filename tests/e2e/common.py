from lib import *
import datetime as dt
from zoneinfo import ZoneInfo

TZ = ZoneInfo('Europe/Madrid')
def next_weekday(wd, weeks_ahead=1):
    """Fecha (YYYY-MM-DD) del próximo día de la semana wd (0=lunes) al menos weeks_ahead*7-6 días en el futuro"""
    d = dt.datetime.now(TZ).date() + dt.timedelta(days=7 * (weeks_ahead - 1) + 1)
    while d.weekday() != wd: d += dt.timedelta(days=1)
    return d.isoformat()

def login(page, uid, email, view='dashboard'):
    page.goto(APP + '/')
    page.evaluate("([k,v]) => localStorage.setItem(k, v)", ['sb-localhost-auth-token', session_json(uid, email)])
    page.goto(APP + f'/#/{view}')
    page.reload()
    page.wait_for_selector('.sidebar')

def goto(page, view):
    page.evaluate(f"window.location.hash = '#/{view}'")
    page.wait_for_timeout(300)

def toast_text(page):
    try:
        page.wait_for_selector('.toast', timeout=4000)
        return page.inner_text('.toast')
    except Exception:
        return ''

def new_browser(p, errors):
    b = p.chromium.launch()
    ctx = b.new_context(viewport={'width': 1400, 'height': 1000})
    page = ctx.new_page()
    page.on('pageerror', lambda e: errors.append('PAGEERR ' + str(e)))
    page.on('console', lambda m: errors.append(m.text) if m.type == 'error' and 'Failed to load resource' not in m.text else None)
    return b, page

def wait_toast(page, text, timeout=5000):
    try:
        page.wait_for_selector(f'.toast:has-text("{text}")', timeout=timeout)
        return True
    except Exception:
        return False

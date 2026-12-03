from lib import *
import sys

def login(page, uid, email):
    page.goto(APP + '/')
    page.evaluate("([k,v]) => localStorage.setItem(k, v)", ['sb-localhost-auth-token', session_json(uid, email)])
    page.goto(APP + '/#/dashboard')
    page.reload()

with sync_playwright() as p:
    b = p.chromium.launch()
    ctx = b.new_context(viewport={'width': 1400, 'height': 900})
    page = ctx.new_page()
    errors = []
    page.on('pageerror', lambda e: errors.append(str(e)))
    page.on('console', lambda m: errors.append(m.text) if m.type == 'error' and 'Failed to load resource' not in m.text else None)

    # 1. sin sesión
    page.goto(APP + '/')
    check('sin sesión muestra acceso', page.get_by_text('Inicia sesión').first.is_visible() or page.locator('.auth-card').is_visible())
    page.goto(APP + '/reservas/no-existe-ninguna')
    page.wait_for_selector('.public-card')
    check('reserva pública inexistente muestra no disponible', 'no está disponible' in page.inner_text('.public-card'))

    # 2. onboarding
    uidA = new_user('a@test.dev')
    login(page, uidA, 'a@test.dev')
    page.wait_for_selector('text=Crea tu clínica')
    check('usuario sin clínica ve onboarding', True)
    page.fill('#ob-name', 'Clínica Aurora')
    check('slug autogenerado', page.input_value('#ob-slug') == 'clinica-aurora', page.input_value('#ob-slug'))
    page.click('button:has-text("Crear clínica")')
    page.wait_for_selector('.sidebar')
    check('tras crear clínica aparece layout', 'Clínica Aurora' in page.inner_text('.sidebar'))
    nav = page.inner_text('.navigation')
    for item in ['Dashboard', 'Solicitudes', 'Citas', 'Clientes', 'Profesionales', 'Servicios', 'Estadísticas']:
        check(f'nav {item}', item in nav)
    check('nav Configuración', 'Configuración' in page.inner_text('.sidebar'))
    page.screenshot(path='s_dashboard.png')
    print('errors:', errors)
    b.close()
print(sum(1 for r in results if r[1]), '/', len(results))

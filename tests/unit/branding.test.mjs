// B-08: la página pública solo muestra imágenes del bucket de branding del propio proyecto
import { check, summary } from './lib.mjs'
import { safeBrandingUrl } from '../../src/lib/branding.ts'
const SB = 'https://abcd.supabase.co'
const ID = '3dca34f4-f3c1-4f23-a50e-93c73d3da474'
const own = `${SB}/storage/v1/object/public/clinic-branding/${ID}/logo-1712345.png`
check('B-08: imagen del bucket propio aceptada', safeBrandingUrl(own, SB) === own)
check('B-08: con barra final en VITE_SUPABASE_URL también', safeBrandingUrl(own, SB + '/') === own)
for (const bad of ['https://tracker.example/p.png', `https://otro.supabase.co/storage/v1/object/public/clinic-branding/${ID}/l.png`,
  `${SB}/storage/v1/object/public/otro-bucket/${ID}/l.png`, `${SB}/storage/v1/object/public/clinic-branding/${ID}/l.png?x=1`,
  `${SB}/storage/v1/object/public/clinic-branding/../${ID}/l.png`, `${SB}/storage/v1/object/public/clinic-branding/${ID}/a)b.png`,
  `${SB}/storage/v1/object/public/clinic-branding/${ID}/l.svg`, `${SB}.evil.example/storage/v1/object/public/clinic-branding/${ID}/l.png`, '', null]) {
  check(`B-08: rechazada ${String(bad).slice(0, 70)}`, safeBrandingUrl(bad, SB) === null)
}
check('B-08: sin VITE_SUPABASE_URL no se muestra nada', safeBrandingUrl(own, undefined) === null)
summary()

// Supabase Edge Function: zed-ai (version 3). Every ZED AI request goes through here.
// Accepts keys from any AI company the admin adds (Google, OpenAI, Anthropic, Groq and others).
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.45.4'
import { callAI } from '../_shared/providers.ts'

const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type', 'Access-Control-Allow-Methods': 'POST, OPTIONS' }
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } })

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
  const { data: { user } } = await sb.auth.getUser((req.headers.get('Authorization') || '').replace('Bearer ', ''))
  if (!user) return j({ error: 'Sign in required' }, 401)
  let body: any
  try { body = await req.json() } catch { return j({ error: 'Bad request' }, 400) }

  const { data: st } = await sb.from('settings').select('value').eq('key', 'ai_models').single()
  const models = (st?.value || { 'gemini-3.8-flash': 1 }) as Record<string, number>
  const names = Object.keys(models)
  const model = typeof body.model === 'string' && body.model in models ? body.model : names[0]
  const cost = models[model] || 1

  const g = await sb.rpc('ai_gate', { uid: user.id, cost })
  if (g.error) return j({ error: g.error.message }, 402)
  const { pool, key: ownKey, remaining } = g.data
  const refund = () => (pool === 'own' ? null : sb.rpc('ai_refund', { uid: user.id, cost }))
  const fail = (kid: number, secs: number, err: string, off = false) => sb.rpc('ai_key_fail', { kid, secs, err: err.slice(0, 180), disable_it: off })
  const pools: string[] = pool === 'own' ? ['own'] : pool === 'pro' ? ['pro', 'basic'] : ['basic']

  let last = '', anyKey = false
  for (const pl of pools) {
    const tried: number[] = []
    for (let i = 0; i < (pl === 'own' ? 1 : 6); i++) {
      let row: any = { key: ownKey }, kid = 0
      if (pl !== 'own') {
        const k = await sb.rpc('ai_pick_key', { pl, skips: tried })
        const r0 = (k.data || [])[0]
        if (!r0) break
        row = r0; kid = r0.id; tried.push(kid)
      }
      anyKey = true
      const res = await callAI(row, model, body)
      if (res.ok) return j({ ...res.data, zed_credits_left: remaining, zed_model: res.model })
      const txt = typeof res.data === 'string' ? res.data : JSON.stringify(res.data)
      last = res.model + ' HTTP ' + res.status + ': ' + txt.replace(/\s+/g, ' ').slice(0, 160)
      if (pl === 'own') return j({ error: 'Your own AI key was rejected (' + last + ')' }, 502)
      const keyBad = /api[_ ]?key|invalid[_ ]api|incorrect api key|not valid/i.test(txt)
      if (res.status === 429) await fail(kid, 120, 'rate limit: ' + last)
      else if (res.status === 400 && keyBad) await fail(kid, 0, 'key invalid: ' + last, true)
      else if (res.status === 401 || res.status === 403) await fail(kid, 600, 'key refused: ' + last)
      else if (res.status === 400) { await refund(); return j({ error: 'Bad request to the AI (' + last + ')' }, 400) }
      else await fail(kid, 30, last)
    }
  }
  await refund()
  if (!anyKey) return j({ error: 'No AI key is available. Admin: add a key under AI keys and make sure it is enabled.' }, 503)
  return j({ error: 'ZED could not reach the AI right now (' + last + ')' }, 503)
})

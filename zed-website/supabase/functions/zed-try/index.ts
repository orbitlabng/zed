// Supabase Edge Function: zed-try. Free "Try Z" preview on the website. No sign-up.
// Uses the shared key pool and a small daily limit per visitor (the IP is hashed).
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.45.4'
import { callAI } from '../_shared/providers.ts'

const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type', 'Access-Control-Allow-Methods': 'POST, OPTIONS' }
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } })
const SYS = 'You are ZED, a personal AI assistant for Windows. This is the free preview on the ZED website. Keep answers short, clear and helpful. If it fits, mention that the full ZED app adds voice, phone control and a 3D workspace.'

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  if (req.method !== 'POST') return j({ error: 'POST only' }, 405)
  let body: any
  try { body = await req.json() } catch { return j({ error: 'Bad request' }, 400) }

  const turns = (Array.isArray(body.messages) ? body.messages.slice(-12) : [])
    .filter((m: any) => m && (m.role === 'user' || m.role === 'assistant') && typeof m.content === 'string' && m.content.trim())
    .map((m: any) => ({ role: m.role === 'assistant' ? 'model' : 'user', parts: [{ text: m.content.slice(0, 2000) }] }))
  if (!turns.length || turns[turns.length - 1].role !== 'user') return j({ error: 'Send a message first.' }, 400)

  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
  const ip = (req.headers.get('x-forwarded-for') || '').split(',')[0].trim() || 'unknown'
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode((Deno.env.get('TRY_SALT') || 'zed') + ':' + ip))
  const h = Array.from(new Uint8Array(hash)).map((b) => b.toString(16).padStart(2, '0')).join('')

  const { data: lim } = await sb.from('settings').select('value').eq('key', 'try_daily_limit').single()
  const g = await sb.rpc('try_gate', { hh: h, lim: Number(lim?.value) || 5 })
  if (g.error || g.data < 0) return j({ error: "You have used today's free tries. Create a free account for more.", limit: true }, 429)

  const { data: st } = await sb.from('settings').select('value').eq('key', 'ai_models').single()
  const model = Object.keys((st?.value || { 'gemini-3.8-flash': 1 }) as Record<string, number>)[0]
  const payload = { contents: turns, systemInstruction: { parts: [{ text: SYS }] }, generationConfig: { maxOutputTokens: 600 } }

  const tried: number[] = []
  for (let i = 0; i < 4; i++) {
    const k = await sb.rpc('ai_pick_key', { pl: 'basic', skips: tried })
    const row = (k.data || [])[0]
    if (!row) break
    tried.push(row.id)
    const res = await callAI(row, model, payload)
    if (res.ok) {
      const text = (res.data?.candidates?.[0]?.content?.parts || []).map((p: any) => p.text || '').join('').trim()
      return j({ text: text || 'ZED had nothing to add. Try asking again.', left: g.data })
    }
    const txt = typeof res.data === 'string' ? res.data : JSON.stringify(res.data)
    await sb.rpc('ai_key_fail', { kid: row.id, secs: 120, err: (res.status + ': ' + txt).slice(0, 180), disable_it: false })
  }
  return j({ error: 'ZED is busy right now. Please try again in a few minutes.' }, 503)
})

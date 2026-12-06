// Edge Function: gaiolas-resumo
// Resumo diário / semanal das gaiolas: números do banco + um parágrafo da IA (ia-fabrica da Tremps),
// enviado pelo MR.ROBOT (whatsapp-bot da Tremps) quando o canal estiver ligado.
//
// Quem chama:
//   - o agendador do banco (_gaiola_cron), com o header x-gaiolas-token (token guardado no Vault);
//   - o site (admin / PCP / gerência logado) só para PRÉVIA: devolve o texto e não envia nada.
// verify_jwt = false: a autenticação é feita aqui dentro (token do agendador OU login de usuário ativo).
// Nenhuma chave secreta neste arquivo: o service_role vem do ambiente da função.

import { createClient } from "npm:@supabase/supabase-js@2";

const TREMPS = "https://dtsrisqueekmommmoqxf.supabase.co/functions/v1";
// Chave PÚBLICA (anon) do projeto Tremps — a mesma que já está no site do Tremps. Não é segredo.
const TREMPS_ANON = Deno.env.get("TREMPS_ANON_KEY") ??
  "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImR0c3Jpc3F1ZWVrbW9tbW1vcXhmIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODEyMjEwMzIsImV4cCI6MjA5Njc5NzAzMn0.Zdo1zJraLw0BanX-o9A2SreMr9tiVHvgrIyTeNqQC6g";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const resposta = (corpo: unknown, status = 200) =>
  new Response(JSON.stringify(corpo), { status, headers: { ...cors, "Content-Type": "application/json" } });

// ---------------------------------------------------------------------------
// Texto
// ---------------------------------------------------------------------------
// deno-lint-ignore no-explicit-any
type Json = any;
const nf = new Intl.NumberFormat("pt-BR");
const n = (v: unknown) => nf.format(Math.round(Number(v) || 0));
const pct = (a: number, b: number) => (b ? (a * 100 / b).toFixed(1).replace(".", ",") + "%" : "—");
const dBR = (iso: string) => String(iso).slice(0, 10).split("-").reverse().join("/");
const hojeSP = () => new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(new Date());
const somaDias = (iso: string, k: number) => {
  const d = new Date(iso + "T12:00:00Z");
  d.setUTCDate(d.getUTCDate() + k);
  return d.toISOString().slice(0, 10);
};
const variacao = (a: number, b: number) =>
  !b ? "" : ` (${a >= b ? "▲" : "▼"} ${Math.abs((a - b) * 100 / b).toFixed(0)}% vs ${n(b)} antes)`;

function montarTexto(tipo: string, d: Json, a: Json | null): string {
  const L: string[] = [];
  L.push(tipo === "semanal"
    ? `*Gaiolas Tremps — semana de ${dBR(d.periodo.ini).slice(0, 5)} a ${dBR(d.periodo.fim)}*`
    : `*Gaiolas Tremps — resumo de ${dBR(d.periodo.ini)}*`);
  L.push("");
  const p = d.producao;
  L.push(`*Produção:* ${n(p.pecas)} peças brutas em ${n(p.gaiolas)} gaiolas${variacao(p.pecas, a?.producao?.pecas ?? 0)}`);
  if (p.externas_lotes) L.push(`Externas (etiqueta azul): ${n(p.externas_pecas)} pç em ${p.externas_lotes} lote(s)`);
  if (p.por_peca?.length) L.push("Mais produzidas: " + p.por_peca.slice(0, 3).map((x: Json) => `${x.peca} ${n(x.pecas)}`).join(" · "));
  L.push(`*Esmaltação:* ${n(d.esmaltacao.lotes)} lote(s) iniciado(s), ${n(d.esmaltacao.pecas)} pç`);
  const e = d.expedicao;
  L.push(`*Expedição:* ${n(e.lotes)} lote(s) · embalado ${n(e.embalado)} pç${e.sobra ? ` · sobra p/ estoque ${n(e.sobra)} pç (não é perda)` : ""}`);
  const perda = Number(d.perda.pecas) || 0;
  let lp = `*Perda real:* ${n(perda)} pç (${pct(perda, e.previsto)} do previsto que chegou)`;
  if (e.previsto && perda * 100 / e.previsto > Number(d.limites.perda_pct_dia)) {
    lp += ` — ⚠ acima do limite de ${String(d.limites.perda_pct_dia).replace(".", ",")}%`;
  }
  L.push(lp);
  if (d.perda.por_motivo?.length) L.push("Motivos: " + d.perda.por_motivo.map((x: Json) => `${x.motivo} ${n(x.pecas)}`).join(" · "));
  if (d.perda.recuperadas) L.push(`Recuperadas no Retrabalho (voltaram para o lote, não é perda): ${n(d.perda.recuperadas)} pç`);
  if (d.recusas) L.push(`Recusas da Esmaltação: ${d.recusas}`);
  if (d.a_mais) {
    L.push(`*Peças a mais:* ${n(d.a_mais_pecas)} pç em ${d.a_mais} lote(s) (só registro)` +
      (d.a_mais_por_peca?.length ? " — " + d.a_mais_por_peca.map((x: Json) => `${x.peca} +${n(x.pecas)}`).join(" · ") : ""));
  }
  if (d.programado) L.push(`*Programado × realizado:* ${n(d.realizado)} de ${n(d.programado)} (${pct(d.realizado, d.programado)})`);
  const g = d.agora;
  L.push("");
  L.push(`*Agora:* pátio ${n(g.patio_pecas)} pç brutas · faltas no Retrabalho ${g.faltas_lotes} (${n(g.faltas_pecas)} pç) · recusas a corrigir ${g.correcoes} · parados há +${d.limites.parada_etapa_horas} h: ${g.parados}`);
  if (d.sobras_paradas?.length) {
    L.push(`Sobras paradas há +${d.limites.sobra_parada_dias} dias: ` +
      d.sobras_paradas.slice(0, 3).map((s: Json) => `${s.peca} ${n(s.saldo)} pç (${s.dias} d)`).join(" · "));
  }
  return L.join("\n");
}

async function analiseIA(tipo: string, d: Json, a: Json | null): Promise<string | null> {
  const pergunta =
    `IMPORTANTE: trate exclusivamente do CONTROLE DE GAIOLAS da TREMPS (fábrica de trempes de fogão): as peças são ` +
    `produzidas, colocadas em gaiolas e passam por jateamento, esmaltação e expedição (embalagem). Não fale de robôs, ` +
    `metas de robô nem de outra empresa. Escreva UM parágrafo curto (3 a 5 frases), em português brasileiro, analisando ` +
    `${tipo === "semanal" ? "a semana" : "o dia"} com base no contexto (periodo_atual e periodo_anterior). Destaque o que ` +
    `merece atenção (perda real, recusas, peças a mais, faltas sem justificar, lotes parados, sobras paradas) e um ponto ` +
    `positivo se houver. Sobra de embalagem NÃO é perda; peças "recuperadas" no Retrabalho também NÃO são perda. Faltas são justificadas pelo setor Retrabalho; peças a mais só ficam registradas (sinal de que a Produção apontou menos do que mandou). Use só os números do contexto, sem inventar, sem emojis, ` +
    `sem listas e sem título.`;
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), 25000);
  try {
    const r = await fetch(`${TREMPS}/ia-fabrica`, {
      method: "POST",
      signal: ctrl.signal,
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${TREMPS_ANON}` },
      body: JSON.stringify({ tipo: "chat", pergunta, contexto: { periodo_atual: d, periodo_anterior: a } }),
    });
    const j = await r.json().catch(() => ({}));
    if (!r.ok || j.error) throw new Error(j.error || `HTTP ${r.status}`);
    const txt = String(j.resposta || "").trim();
    return txt || null;
  } catch (e) {
    console.error("ia-fabrica:", e instanceof Error ? e.message : e);
    return null;
  } finally {
    clearTimeout(t);
  }
}

// ---------------------------------------------------------------------------
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return resposta({ error: "Use POST." }, 405);

  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const body: Json = await req.json().catch(() => ({}));

  // 1. Quem está chamando?
  let viaAgendador = false;
  let previa = body.previa === true;
  const token = req.headers.get("x-gaiolas-token");
  if (token) {
    const { data, error } = await sb.rpc("_gaiola_cron_token");
    if (error || !data || data !== token) return resposta({ error: "Token inválido." }, 401);
    viaAgendador = true;
  } else {
    const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!jwt) return resposta({ error: "Faça login." }, 401);
    const { data: quem } = await sb.auth.getUser(jwt);
    if (!quem?.user) return resposta({ error: "Sessão inválida. Faça login de novo." }, 401);
    const { data: eu } = await sb.from("gaiola_usuarios").select("perfis, ativo").eq("id", quem.user.id).maybeSingle();
    const perfis: string[] = eu?.perfis ?? [];
    if (!eu?.ativo || !perfis.some((p) => ["admin", "pcp", "gerencia"].includes(p))) {
      return resposta({ error: "Seu usuário não pode ver o resumo." }, 403);
    }
    previa = true; // pelo site é sempre prévia: nunca envia
  }

  // 2. Período
  const tipo = body.tipo === "semanal" ? "semanal" : "diario";
  let ini: string, fim: string;
  if (/^\d{4}-\d{2}-\d{2}$/.test(body.ini ?? "") && /^\d{4}-\d{2}-\d{2}$/.test(body.fim ?? "")) {
    ini = body.ini; fim = body.fim;
  } else if (tipo === "diario") {
    ini = fim = hojeSP();
  } else {
    const h = hojeSP();
    const dow = new Date(h + "T12:00:00Z").getUTCDay();
    const segunda = somaDias(h, -((dow + 6) % 7));
    ini = somaDias(segunda, -7); fim = somaDias(segunda, -1); // semana passada (seg a dom)
  }
  const dias = tipo === "semanal" ? 7 : 1;

  // 3. Números (teste: o agendador pode mandar dados prontos numa prévia, sem tocar no banco)
  let d: Json, a: Json | null;
  if (viaAgendador && previa && body.dados) {
    d = body.dados; a = body.anterior ?? null;
  } else {
    const [r1, r2] = await Promise.all([
      sb.rpc("_gaiola_resumo_dados", { p_ini: ini, p_fim: fim }),
      sb.rpc("_gaiola_resumo_dados", { p_ini: somaDias(ini, -dias), p_fim: somaDias(fim, -dias) }),
    ]);
    if (r1.error) return resposta({ error: r1.error.message }, 500);
    d = r1.data; a = r2.error ? null : r2.data;
  }
  const chave: string | null = typeof body.chave === "string" ? body.chave : null;

  if (!previa && !Number(d.movimento)) {
    if (chave) await sb.from("gaiola_alertas").update({ status: "sem_movimento", mensagem: "Sem movimento no período: resumo não enviado." }).eq("chave", chave);
    return resposta({ ok: true, sem_movimento: true });
  }

  // 4. Texto + IA
  let texto = montarTexto(tipo, d, a);
  const ia = Number(d.movimento) ? await analiseIA(tipo, d, a) : null;
  if (ia) texto += `\n\n*Análise*\n${ia}`;
  if (previa) return resposta({ ok: true, previa: true, texto, ia: !!ia, periodo: { ini, fim } });

  // 5. Envio (só com canal ligado)
  const { data: ps } = await sb.from("gaiola_parametros").select("chave, valor").in("chave", ["alertas", "envio_resumo"]);
  const cfg = ps?.find((x: Json) => x.chave === "alertas")?.valor ?? {};
  const res = ps?.find((x: Json) => x.chave === "envio_resumo")?.valor ?? {};
  if (cfg.canal !== "whatsapp") {
    if (chave) await sb.from("gaiola_alertas").update({ status: "sem_canal", mensagem: texto }).eq("chave", chave);
    return resposta({ ok: true, sem_canal: true });
  }
  const fones = [...new Set(((res.whatsapp ?? []) as unknown[]).map(String).filter((f) => /^[0-9]{10,15}$/.test(f)))];
  if (!fones.length) {
    if (chave) await sb.from("gaiola_alertas").update({ status: "erro", mensagem: texto, erro: "Nenhum número para o resumo." }).eq("chave", chave);
    return resposta({ ok: false, error: "Nenhum número para o resumo." });
  }
  const erros: string[] = [];
  for (const f of fones) {
    try {
      const r = await fetch(`${TREMPS}/whatsapp-bot`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ tipo: "alerta", phone: f, mensagem: texto, dedup_key: `gaiolas_${chave ?? tipo + "_" + ini}_${f}` }),
      });
      if (!r.ok) erros.push(`${f}: HTTP ${r.status}`);
    } catch (e) {
      erros.push(`${f}: ${e instanceof Error ? e.message : e}`);
    }
  }
  if (chave) {
    await sb.from("gaiola_alertas").update({
      mensagem: texto,
      status: erros.length === fones.length ? "erro" : "enviado",
      destinos: fones,
      enviado_em: new Date().toISOString(),
      erro: erros.length ? erros.join("; ") : null,
    }).eq("chave", chave);
  }
  return resposta({ ok: true, enviados: fones.length - erros.length, erros });
});

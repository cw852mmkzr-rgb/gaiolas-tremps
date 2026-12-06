// Edge Function: gaiolas-push
// Manda a notificação (Web Push) de um alarme para os celulares inscritos do setor de destino.
// Chamada só pelo banco (gatilho de alarme e job de repetição), com o header x-gaiolas-token.
//   POST { alarme_id }          -> envia o alarme
//   POST { acao: "preparar" }   -> só garante que as chaves VAPID existem (gera na 1ª vez)
// As chaves VAPID são geradas aqui e guardadas no Vault (_gaiola_vapid_salvar). A privada nunca sai do servidor.
//   POST { teste: true, token, atraso }  -> TESTE pedido pelo próprio celular: espera `atraso` s
//        (padrão 15, máx. 30, para dar tempo de bloquear a tela) e manda uma notificação só para
//        ESTE celular. Autentica pelo token do pareamento. Não cria alarme nem entra no histórico.
// verify_jwt = false: a autenticação é o token do agendador (Vault) ou, no teste, o do pareamento.

import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const SITE = "https://gaiolas.robotics100.com.br";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const espera = (ms: number) => new Promise((r) => setTimeout(r, ms));

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Use POST." }, 405);
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const body = await req.json().catch(() => ({}));

  // 1. Quem chama: o banco (token do agendador) ou, no teste, o próprio celular (token do pareamento)
  let celTeste: { id: string; apelido: string } | null = null;
  if (body.teste === true) {
    const tk = String(body.token ?? "");
    if (!/^[0-9a-f]{40,80}$/i.test(tk)) return json({ error: "Este celular não está pareado." }, 401);
    const { data: cel } = await sb.rpc("_gaiola_conta_celular", { p_token: tk });
    if (!cel) return json({ error: "Este celular não está pareado." }, 401);
    if (!cel.ativo) return json({ error: "Este celular está BLOQUEADO." }, 403);
    celTeste = { id: cel.id, apelido: cel.apelido };
  } else {
    const token = req.headers.get("x-gaiolas-token");
    const { data: certo } = await sb.rpc("_gaiola_cron_token");
    if (!token || !certo || token !== certo) return json({ error: "Token inválido." }, 401);
  }

  // 2. Chaves VAPID (gera e guarda na primeira vez)
  let { data: chaves } = await sb.rpc("_gaiola_vapid");
  if (!chaves?.publica || !chaves?.privada) {
    const novas = webpush.generateVAPIDKeys();
    const r = await sb.rpc("_gaiola_vapid_salvar", { p_publica: novas.publicKey, p_privada: novas.privateKey });
    if (r.error) return json({ error: "Não consegui guardar as chaves: " + r.error.message }, 500);
    chaves = r.data;
  }
  webpush.setVapidDetails(SITE, chaves.publica, chaves.privada);

  if (body.acao === "preparar" && !celTeste) return json({ ok: true, chave_publica: chaves.publica });

  // TESTE: só as inscrições deste celular, depois do atraso
  if (celTeste) {
    const { data: insc } = await sb.from("gaiola_push_inscricoes")
      .select("id, endpoint, p256dh, auth").eq("dispositivo_id", celTeste.id).eq("ativo", true);
    if (!insc || !insc.length) return json({ ok: false, inscricoes: 0, error: "Os alarmes ainda não foram ativados neste celular." });
    const atraso = Math.max(0, Math.min(30, Number(body.atraso ?? 15) || 0));
    await espera(atraso * 1000);
    const carga = JSON.stringify({
      titulo: "Teste de alarme — " + celTeste.apelido,
      corpo: "Se chegou com o celular bloqueado, os alarmes estão funcionando. Toque para abrir.",
      url: "/", tag: "teste-" + celTeste.id, alarme_id: null,
    });
    let ok = 0, ruins = 0;
    for (const s of insc) {
      try {
        await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, carga, { TTL: 120, urgency: "high" });
        ok++;
        await sb.from("gaiola_push_inscricoes").update({ ultimo_ok_em: new Date().toISOString(), falhas: 0 }).eq("id", s.id);
      } catch (e) {
        const st = (e as { statusCode?: number }).statusCode;
        if (st === 404 || st === 410) await sb.from("gaiola_push_inscricoes").update({ ativo: false }).eq("id", s.id);
        ruins++;
        console.error("push teste", st, e instanceof Error ? e.message : e);
      }
    }
    return json({ ok: ok > 0, inscricoes: insc.length, enviados: ok, falhas: ruins });
  }

  // 3. O alarme e os celulares do setor
  const id = Number(body.alarme_id);
  if (!id) return json({ error: "alarme_id obrigatório." }, 400);
  const { data: al } = await sb.from("gaiola_alarmes").select("*").eq("id", id).maybeSingle();
  if (!al) return json({ error: "Alarme não encontrado." }, 404);
  if (al.visto_em || al.encerrado_em) return json({ ok: true, ignorado: "já visto ou encerrado" });

  const { data: inscricoes } = await sb.from("gaiola_push_inscricoes")
    .select("id, endpoint, p256dh, auth, dispositivo_id, gaiola_dispositivos!inner(ativo)")
    .eq("setor", al.setor_destino).eq("ativo", true).eq("gaiola_dispositivos.ativo", true);

  const payload = JSON.stringify({
    titulo: al.titulo,
    corpo: al.mensagem + (al.toques > 1 ? ` (${al.toques}º aviso — ninguém tocou em "Recebido" ainda)` : ""),
    url: `/?ciclo=${al.ciclo_id}&alarme=${al.id}`,
    tag: `alarme-${al.id}`,
    alarme_id: al.id,
  });

  let enviados = 0, removidos = 0, falhas = 0;
  await Promise.all((inscricoes ?? []).map(async (s: { id: number; endpoint: string; p256dh: string; auth: string }) => {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload,
        { TTL: 300, urgency: "high", topic: `alarme${al.id}` });
      enviados++;
      await sb.from("gaiola_push_inscricoes").update({ ultimo_ok_em: new Date().toISOString(), falhas: 0 }).eq("id", s.id);
    } catch (e) {
      const st = (e as { statusCode?: number }).statusCode;
      if (st === 404 || st === 410) {
        removidos++; // inscrição vencida (app desinstalado, permissão tirada)
        await sb.from("gaiola_push_inscricoes").update({ ativo: false }).eq("id", s.id);
      } else {
        falhas++; // falha passageira (rede, serviço do Google): o próximo toque tenta de novo
        console.error("push", st, e instanceof Error ? e.message : e);
      }
    }
  }));
  return json({ ok: true, alarme: al.id, inscricoes: (inscricoes ?? []).length, enviados, removidos, falhas });
});

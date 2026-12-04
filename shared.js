/* =====================================================================
   Gaiolas NFC — Tremps · código comum a todas as páginas
   Precisa de: supabase-js v2 (CDN) carregado antes deste arquivo.
   Só chave PÚBLICA aqui. Nunca coloque service_role / Gemini neste repo.
   ===================================================================== */
(function () {
  'use strict';

  const G = (window.G = {});

  // ------------------------------------------------------------------
  // Configuração
  // ------------------------------------------------------------------
  G.SUPABASE_URL = 'https://pbxdedltrnnsfihissuq.supabase.co';
  G.SUPABASE_KEY = 'sb_publishable_GsGJt86tb_ieElxwsI53RA_dcoFLaZV'; // chave pública
  // Domínio FIXO: vai gravado nas tags NFC (que nunca são regravadas). Não mude depois de gravar.
  G.SITE_URL = 'https://gaiolas.robotics100.com.br';
  G.NOME = 'Gestão Gaiolas NFC';
  // Símbolo do sistema (gaiola), herda a cor do texto
  G.LOGO_SVG = '<svg viewBox="22 14 56 64" aria-hidden="true" focusable="false"><g fill="none" stroke="currentColor" stroke-width="5.5" stroke-linejoin="round"><rect x="28.5" y="26.5" width="43" height="47" rx="5"/><path d="M39.5 29v42M50 29v42M60.5 29v42M31 50h38"/></g><path d="M42 17h16v7h-4v-3.5h-8V24h-4z" fill="currentColor"/></svg>';
  G.TZ = 'America/Sao_Paulo';
  G.DOMINIO_LOGIN = 'gaiolas.local';
  G.SEM_REDE = 'Sem conexão — nada foi registrado.';

  // Logout automático por inatividade (troca de turno)
  G.HORAS_INATIVO_PAREADO = 4;    // celular pareado de setor
  G.HORAS_INATIVO_PESSOAL = 12;   // PC / celular de PCP e gerência

  G.LIB = {
    qrcode: 'https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/qrcode.js',
    jsqr: 'https://cdn.jsdelivr.net/npm/jsqr@1.4.0/dist/jsQR.js',
    chart: 'https://cdn.jsdelivr.net/npm/chart.js@4.4.1/dist/chart.umd.min.js',
    xlsx: 'https://cdn.jsdelivr.net/npm/xlsx@0.18.5/dist/xlsx.full.min.js',
  };

  G.sb = window.supabase.createClient(G.SUPABASE_URL, G.SUPABASE_KEY, {
    auth: { persistSession: true, autoRefreshToken: true, storageKey: 'gaiola_auth' },
  });

  // ------------------------------------------------------------------
  // Setores, perfis, status
  // ------------------------------------------------------------------
  G.SETORES = {
    producao: { nome: 'Produção', cor: '#1d4ed8' },
    esmaltacao: { nome: 'Esmaltação', cor: '#d97706' },
    expedicao: { nome: 'Expedição', cor: '#15803d' },
  };
  G.PERFIS = {
    producao: 'Produção',
    esmaltacao: 'Esmaltação',
    expedicao: 'Expedição',
    pcp: 'PCP',
    gerencia: 'Gerência',
    admin: 'Admin',
  };
  G.setorNome = (s) => (G.SETORES[s] ? G.SETORES[s].nome : G.PERFIS[s] || s || '—');

  G.STATUS = {
    vazia: { nome: 'Disponível', cls: 'cinza' },
    aguardando_jateamento: { nome: 'Aguardando jateamento', cls: 'jateamento' },
    disponivel_esmaltacao: { nome: 'Disponível estoque bruto', cls: 'producao' },
    correcao_producao: { nome: 'Em correção', cls: 'vermelho' },
    em_esmaltacao: { nome: 'Em esmaltação', cls: 'esmaltacao' },
    aguardando_embalagem: { nome: 'Aguardando embalagem', cls: 'expedicao' },
    correcao_quantidade: { nome: 'Correção de quantidade', cls: 'vermelho' },
    pendente_justificativa: { nome: 'Falta pendente', cls: 'vermelho' },
    encerrada: { nome: 'Encerrada', cls: 'ok' },
    cancelada: { nome: 'Cancelada', cls: 'cinza' },
  };
  G.statusInfo = (s) => G.STATUS[s] || { nome: s || '—', cls: 'cinza' };
  G.seloStatus = (s) => {
    const i = G.statusInfo(s);
    return `<span class="selo ${i.cls}">${G.esc(i.nome)}</span>`;
  };

  G.ACOES = {
    cadastro_gaiola: 'Gaiola cadastrada',
    situacao_gaiola: 'Situação da tag alterada',
    abrir: 'Gaiola apontada',
    liberar_jateamento: 'Liberada após jateamento',
    recusar: 'Recusada pela Esmaltação',
    corrigir: 'Corrigida pela Produção',
    iniciar_esmaltacao: 'Esmaltação iniciada',
    registrar_externa: 'Etiqueta azul registrada',
    receber: 'Recebida na Expedição',
    expedir: 'Registrada na Expedição',
    corrigir_quantidade: 'Quantidade corrigida',
    justificar: 'Falta justificada',
    encerrar: 'Lote encerrado',
    cancelar: 'Lote cancelado',
  };

  G.CAMPOS = {
    cliente: 'Cliente',
    codigo_peca: 'Cód. / Peça',
    quantidade: 'Quantidade',
    quem_fez: 'Quem fez',
    pre_inspecao_por: 'Pré-inspeção',
    destino: 'Destino',
    status: 'Status',
  };

  // ------------------------------------------------------------------
  // Utilidades
  // ------------------------------------------------------------------
  G.esc = (s) =>
    String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
  G.$ = (sel, raiz = document) => raiz.querySelector(sel);
  G.$$ = (sel, raiz = document) => Array.from(raiz.querySelectorAll(sel));
  G.el = (html) => {
    const t = document.createElement('template');
    t.innerHTML = html.trim();
    return t.content.firstElementChild;
  };
  G.fmtNum = (n) => (n == null ? '—' : Number(n).toLocaleString('pt-BR'));

  const fmt = (op) => new Intl.DateTimeFormat('pt-BR', { timeZone: G.TZ, ...op });
  const fDH = fmt({ day: '2-digit', month: '2-digit', year: '2-digit', hour: '2-digit', minute: '2-digit' });
  const fD = fmt({ day: '2-digit', month: '2-digit', year: 'numeric' });
  const fH = fmt({ hour: '2-digit', minute: '2-digit' });
  G.fmtDataHora = (d) => (d ? fDH.format(new Date(d)) : '—');
  G.fmtData = (d) => {
    if (!d) return '—';
    if (/^\d{4}-\d{2}-\d{2}$/.test(d)) { const [a, m, dd] = d.split('-'); return `${dd}/${m}/${a}`; }
    return fD.format(new Date(d));
  };
  G.fmtHora = (d) => (d ? fH.format(new Date(d)) : '—');
  G.hojeSP = () => new Intl.DateTimeFormat('en-CA', { timeZone: G.TZ }).format(new Date());
  G.somaDias = (iso, n) => { const d = new Date(iso + 'T12:00:00Z'); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
  G.inicioDia = (iso) => `${iso}T00:00:00-03:00`;   // São Paulo não tem horário de verão desde 2019
  G.diasEntre = (a, b) => Math.round((new Date(b + 'T12:00:00Z') - new Date(a + 'T12:00:00Z')) / 86400000);
  // Períodos dos relatórios, com o período anterior equivalente para comparar
  G.periodo = (tipo, iniP, fimP) => {
    const hoje = G.hojeSP();
    const [a, m, d] = hoje.split('-').map(Number);
    const p2 = (n) => String(n).padStart(2, '0');
    const fimMes = (ano, mes) => new Date(Date.UTC(ano, mes, 0)).getUTCDate();
    let ini, fim = hoje, aIni, aFim, nome;
    if (tipo === 'hoje') { ini = hoje; aIni = aFim = G.somaDias(hoje, -1); nome = 'Hoje'; }
    else if (tipo === 'semana') {
      const dow = new Date(hoje + 'T12:00:00Z').getUTCDay();
      ini = G.somaDias(hoje, -((dow + 6) % 7));
      aIni = G.somaDias(ini, -7); aFim = G.somaDias(hoje, -7); nome = 'Esta semana';
    } else if (tipo === 'mes') {
      ini = `${a}-${p2(m)}-01`;
      const am = m === 1 ? 12 : m - 1, aa = m === 1 ? a - 1 : a;
      aIni = `${aa}-${p2(am)}-01`; aFim = `${aa}-${p2(am)}-${p2(Math.min(d, fimMes(aa, am)))}`; nome = 'Este mês';
    } else if (tipo === 'ano') {
      ini = `${a}-01-01`; aIni = `${a - 1}-01-01`; aFim = `${a - 1}-${p2(m)}-${p2(Math.min(d, fimMes(a - 1, m)))}`; nome = 'Este ano';
    } else {
      ini = iniP; fim = fimP;
      if (ini > fim) [ini, fim] = [fim, ini];
      const n = G.diasEntre(ini, fim) + 1;
      aIni = G.somaDias(ini, -n); aFim = G.somaDias(ini, -1); nome = 'Personalizado';
    }
    const rot = (x, y) => (x === y ? G.fmtData(x) : `${G.fmtData(x)} a ${G.fmtData(y)}`);
    return { tipo, nome, ini, fim, rotulo: rot(ini, fim), dias: G.diasEntre(ini, fim) + 1, anterior: { ini: aIni, fim: aFim, rotulo: rot(aIni, aFim) } };
  };
  // Seletor de período (Hoje/Semana/Mês/Ano/datas). Guarda na URL (?p=mes ou ?de=…&ate=…).
  G.controlePeriodo = (alvo, { padrao = 'mes', aoMudar }) => {
    const u = new URLSearchParams(location.search);
    let tipo = u.get('de') && u.get('ate') ? 'personalizado' : (u.get('p') || padrao);
    let de = u.get('de') || G.hojeSP(), ate = u.get('ate') || G.hojeSP();
    alvo.innerHTML = `<div class="periodo">
      ${[['hoje', 'Hoje'], ['semana', 'Semana'], ['mes', 'Mês'], ['ano', 'Ano']].map(([k, t]) => `<button class="btn btn-pequeno" data-p="${k}">${t}</button>`).join('')}
      <span class="periodo-datas"><input class="input" type="date" data-de max="${G.hojeSP()}"> <span class="muted">a</span> <input class="input" type="date" data-ate max="${G.hojeSP()}"></span>
      <span class="muted pequeno" data-comp></span>
    </div>`;
    const inDe = G.$('[data-de]', alvo), inAte = G.$('[data-ate]', alvo);
    const atual = () => G.periodo(tipo, de, ate);
    const aplicar = () => {
      const p = atual();
      G.$$('[data-p]', alvo).forEach((b) => b.classList.toggle('btn-primario', b.dataset.p === tipo));
      inDe.value = p.ini; inAte.value = p.fim;
      G.$('[data-comp]', alvo).textContent = `Comparando com ${p.anterior.rotulo}`;
      const q = new URLSearchParams(location.search);
      ['p', 'de', 'ate'].forEach((k) => q.delete(k));
      if (tipo === 'personalizado') { q.set('de', p.ini); q.set('ate', p.fim); } else q.set('p', tipo);
      history.replaceState(null, '', '?' + q.toString());
      aoMudar && aoMudar(p);
    };
    G.$$('[data-p]', alvo).forEach((b) => b.addEventListener('click', () => { tipo = b.dataset.p; aplicar(); }));
    const datas = () => { if (inDe.value && inAte.value) { tipo = 'personalizado'; de = inDe.value; ate = inAte.value; aplicar(); } };
    inDe.addEventListener('change', datas);
    inAte.addEventListener('change', datas);
    aplicar();
    return { periodo: atual };
  };
  // Comparação com o período anterior: seta + % + valor anterior (nunca só cor)
  G.deltaHTML = (a, b, { maiorEhBom = true, fmt = G.fmtNum } = {}) => {
    if (!b) return a ? '<span class="muted">sem base no período anterior</span>' : '<span class="muted">igual ao anterior (0)</span>';
    const pct = ((a - b) / b) * 100;
    if (Math.abs(pct) < 0.5) return `<span class="muted">igual ao anterior (${fmt(b)})</span>`;
    const bom = (pct > 0) === maiorEhBom;
    return `<span class="${bom ? 'delta-bom' : 'delta-ruim'}">${pct > 0 ? '▲' : '▼'} ${Math.abs(pct).toFixed(0)}%</span> <span class="muted">vs ${fmt(b)}</span>`;
  };
  G.haQuanto = (d) => {
    if (!d) return '—';
    const s = Math.max(0, (Date.now() - new Date(d).getTime()) / 1000);
    if (s < 60) return 'agora';
    const m = Math.floor(s / 60);
    if (m < 60) return `há ${m} min`;
    const h = Math.floor(m / 60);
    if (h < 24) return `há ${h} h${m % 60 ? ' ' + (m % 60) + ' min' : ''}`;
    const dias = Math.floor(h / 24);
    return `há ${dias} dia${dias > 1 ? 's' : ''}`;
  };

  G.carregarScript = (url) =>
    new Promise((ok, falha) => {
      if (document.querySelector(`script[src="${url}"]`)) {
        const s = document.querySelector(`script[src="${url}"]`);
        if (s.dataset.ok) return ok();
        s.addEventListener('load', () => ok());
        s.addEventListener('error', () => falha(new Error('Falha ao carregar biblioteca.')));
        return;
      }
      const s = document.createElement('script');
      s.src = url;
      s.onload = () => { s.dataset.ok = '1'; ok(); };
      s.onerror = () => falha(new Error('Sem conexão para carregar a biblioteca.'));
      document.head.appendChild(s);
    });

  G.vibrar = (p = 80) => { try { navigator.vibrate && navigator.vibrate(p); } catch (_) {} };
  G.bipe = (tipo = 'ok') => {
    try {
      const Ctx = window.AudioContext || window.webkitAudioContext;
      if (!Ctx) return;
      G._audio = G._audio || new Ctx();
      const a = G._audio, o = a.createOscillator(), g = a.createGain();
      o.type = 'sine';
      o.frequency.value = tipo === 'erro' ? 220 : 880;
      g.gain.setValueAtTime(0.0001, a.currentTime);
      g.gain.exponentialRampToValueAtTime(0.3, a.currentTime + 0.02);
      g.gain.exponentialRampToValueAtTime(0.0001, a.currentTime + (tipo === 'erro' ? 0.5 : 0.15));
      o.connect(g).connect(a.destination);
      o.start();
      o.stop(a.currentTime + (tipo === 'erro' ? 0.5 : 0.16));
    } catch (_) {}
  };

  // ------------------------------------------------------------------
  // Banco: erros em português, sem rede = nada registrado
  // ------------------------------------------------------------------
  G.msgErro = (e) => {
    let m = (e && (e.message || e.error_description || e.error)) || String(e || 'Erro desconhecido.');
    if (/failed to fetch|networkerror|load failed|network request failed|fetch failed|failed to send/i.test(m)) return G.SEM_REDE;
    if (/jwt expired|invalid jwt|refresh token/i.test(m)) return 'Sessão expirada. Entre de novo.';
    if (/gaiolas_tag_uid_key/.test(m)) return 'Esta tag já está vinculada a outra gaiola.';
    if (/duplicate key/i.test(m)) return 'Esse registro já existe.';
    if (/gaiolas_codigo_check/.test(m)) return 'Código inválido. Use o formato ART-0001.';
    return m;
  };
  G.rpc = async (nome, args = {}) => {
    if (!navigator.onLine) throw new Error(G.SEM_REDE);
    let r;
    try { r = await G.sb.rpc(nome, args); } catch (e) { throw new Error(G.msgErro(e)); }
    if (r.error) throw new Error(G.msgErro(r.error));
    return r.data;
  };
  // Leitura: G.q(G.sb.from('x').select('*'))
  G.q = async (consulta) => {
    let r;
    try { r = await consulta; } catch (e) { throw new Error(G.msgErro(e)); }
    if (r.error) throw new Error(G.msgErro(r.error));
    return r.data;
  };
  // Todas as linhas (o banco devolve no máximo 1000 por vez): G.todos(() => G.sb.from('x').select('*').eq(...))
  G.todos = async (montar) => {
    const tam = 1000;
    let out = [];
    for (let i = 0; ; i += tam) {
      const parte = await G.q(montar().range(i, i + tam - 1));
      out = out.concat(parte);
      if (parte.length < tam) return out;
    }
  };
  G.funcao = async (nome, body) => {
    if (!navigator.onLine) throw new Error(G.SEM_REDE);
    const { data, error } = await G.sb.functions.invoke(nome, { body });
    if (error) {
      let m = error.message;
      try { const j = await error.context.json(); if (j && j.error) m = j.error; } catch (_) {}
      throw new Error(G.msgErro(m));
    }
    if (data && data.error) throw new Error(data.error);
    return data;
  };

  // ------------------------------------------------------------------
  // Linha do tempo de um lote. eventos: [{ setor, responsavel, acao, dados, alteracoes, motivo, em, celular? }]
  // ------------------------------------------------------------------
  G.linhaTempoHTML = (eventos, { maisNovoPrimeiro = true } = {}) => {
    const ev = (eventos || []).slice();
    if (maisNovoPrimeiro) ev.reverse();
    if (!ev.length) return '<p class="muted">Sem registros.</p>';
    const corSetor = (s) => (G.SETORES[s] ? G.SETORES[s].cor : '#334155');
    return `<ol class="linha-tempo">${ev.map((e) => {
      const d = e.dados || {};
      const alt = (e.alteracoes || []).map((a) => `<div class="alteracao">${G.esc(G.CAMPOS[a.campo] || a.campo)}: <s>${G.esc(a.de)}</s> → <strong>${G.esc(a.para)}</strong></div>`).join('');
      let extra = '';
      if (e.acao === 'abrir' && d.cliente) extra = `<div class="pequeno">${G.esc(d.cliente)} · ${G.esc(d.codigo_peca)} · ${G.fmtNum(d.quantidade)} pç · ${d.destino === 'jatear' ? 'Jatear' : 'Esmaltar'}</div>`;
      if (e.acao === 'registrar_externa' && d.cliente) extra = `<div class="pequeno">${G.esc(d.cliente)} · ${G.esc(d.codigo_peca)} · ${G.fmtNum(d.quantidade)} pç</div>`;
      if (e.acao === 'recusar' && d.campos) extra = `<div class="pequeno">Campos: ${d.campos.map((k) => G.esc(G.CAMPOS[k] || k)).join(', ')}</div>`;
      if (e.acao === 'expedir') extra = `<div class="pequeno">Chegou ${G.fmtNum(d.recebido)} (embalado ${G.fmtNum(d.embalado_da_gaiola)} + sobra ${G.fmtNum(d.sobra_gerada)})${d.sobra_usada ? ` · usou ${G.fmtNum(d.sobra_usada)} do estoque` : ''}${d.falta ? ` · falta ${G.fmtNum(d.falta)}` : ''}${d.excesso ? ` · a mais ${G.fmtNum(d.excesso)}` : ''}</div>`;
      if (e.acao === 'justificar' && d.itens) extra = `<div class="pequeno">${d.itens.map((i) => `${G.fmtNum(i.quantidade)} pç`).join(' + ')} = ${G.fmtNum(d.total)} pç</div>`;
      if (e.acao === 'corrigir_quantidade') extra = `<div class="pequeno">Nova quantidade ${G.fmtNum(d.quantidade)}${d.falta ? ` · falta ${G.fmtNum(d.falta)}` : ''}</div>`;
      if (e.acao === 'situacao_gaiola' && d.situacao) extra = `<div class="pequeno">Situação: ${G.esc(d.situacao)}</div>`;
      return `<li style="--cor:${['recusar', 'cancelar'].includes(e.acao) ? 'var(--vermelho)' : corSetor(e.setor)}">
        <div><strong>${G.esc(G.ACOES[e.acao] || e.acao)}</strong></div>
        <div class="quando">${G.fmtDataHora(e.em)} · ${G.esc(G.setorNome(e.setor))}${e.responsavel ? ' · ' + G.esc(e.responsavel) : ''}${e.celular ? ' · ' + G.esc(e.celular) : ''}</div>
        ${e.motivo ? `<div class="pequeno">Motivo: ${G.esc(e.motivo)}</div>` : ''}
        ${extra}${alt}
      </li>`;
    }).join('')}</ol>`;
  };

  // ------------------------------------------------------------------
  // Celular pareado (token guardado no aparelho)
  // ------------------------------------------------------------------
  G.token = () => localStorage.getItem('gaiola_token');
  G.dispositivo = () => { try { return JSON.parse(localStorage.getItem('gaiola_dispositivo') || 'null'); } catch (_) { return null; } };
  G.salvarPareamento = ({ token, setor, apelido }) => {
    localStorage.setItem('gaiola_token', token);
    localStorage.setItem('gaiola_dispositivo', JSON.stringify({ setor, apelido, em: new Date().toISOString() }));
  };
  G.esquecerPareamento = () => { localStorage.removeItem('gaiola_token'); localStorage.removeItem('gaiola_dispositivo'); };

  // ------------------------------------------------------------------
  // Sessão: usuário + PIN
  // ------------------------------------------------------------------
  G.eu = null;
  G.temPerfil = (eu, ...perfis) => !!eu && (eu.perfis.includes('admin') || perfis.some((p) => eu.perfis.includes(p)));

  G.carregarEu = async () => {
    const { data } = await G.sb.auth.getSession();
    if (!data || !data.session) { G.eu = null; return null; }
    try {
      G.eu = await G.rpc('gaiola_eu');
      return G.eu;
    } catch (e) {
      if (/bloqueado|sem cadastro|faça login|sessão expirada/i.test(e.message)) {
        await G.sb.auth.signOut({ scope: 'local' });
        G.eu = null;
        sessionStorage.setItem('gaiola_msg_login', e.message);
        return null;
      }
      throw e;
    }
  };

  G.entrar = async (usuario, pin) => {
    usuario = String(usuario || '').trim().toLowerCase();
    if (!/^[a-z0-9._-]{3,30}$/.test(usuario)) throw new Error('Digite o seu usuário.');
    if (!/^\d{6}$/.test(pin)) throw new Error('O PIN tem 6 números.');
    if (!navigator.onLine) throw new Error('Sem conexão. Verifique a internet.');
    const { error } = await G.sb.auth.signInWithPassword({ email: `${usuario}@${G.DOMINIO_LOGIN}`, password: pin });
    if (error) {
      if (/invalid login|invalid credentials/i.test(error.message)) throw new Error('Usuário ou PIN incorreto.');
      if (/banned/i.test(error.message)) throw new Error('Usuário bloqueado. Procure o administrador.');
      throw new Error(G.msgErro(error));
    }
    const eu = await G.carregarEu();
    if (!eu) throw new Error(sessionStorage.getItem('gaiola_msg_login') || 'Não foi possível entrar.');
    sessionStorage.removeItem('gaiola_msg_login');
    G.marcarUso(true);
    return eu;
  };

  // Celular pareado entra sozinho, sem usuário/PIN: a Edge Function gaiola-celular troca o
  // token do pareamento por uma sessão da conta interna do celular (usuário cel-xxxx).
  G.ehCelular = (eu) => !!(eu && /^cel-/.test(eu.usuario || ''));
  G.entrarComoCelular = async () => {
    const { data, error } = await G.sb.functions.invoke('gaiola-celular', { body: { token: G.token() } });
    if (error) {
      let msg = 'Sem conexão. Confira a internet e tente de novo.', status = 0;
      try { status = error.context.status; const c = await error.context.json(); if (c && c.error) msg = c.error; } catch (_) {}
      const e = new Error(msg);
      e.status = status;
      throw e;
    }
    const { error: e2 } = await G.sb.auth.verifyOtp({ token_hash: data.token_hash, type: 'email' });
    if (e2) throw new Error('Não consegui entrar com este celular. Tente de novo.');
    return G.carregarEu();
  };

  G.sair = async (msg) => {
    try { await G.sb.auth.signOut({ scope: 'local' }); } catch (_) {}
    localStorage.removeItem('gaiola_ultimo_uso');
    if (msg) sessionStorage.setItem('gaiola_msg_login', msg);
    location.reload();
  };

  // Logout automático depois de X horas sem uso
  let _ultimaMarca = 0;
  G.marcarUso = (forcar) => {
    const agora = Date.now();
    if (!forcar && agora - _ultimaMarca < 30000) return;
    _ultimaMarca = agora;
    localStorage.setItem('gaiola_ultimo_uso', String(agora));
  };
  G.vigiarInatividade = async (horas) => {
    if (!horas) return false;
    const limite = horas * 3600 * 1000;
    const checar = async () => {
      if (!G.eu) return false;
      const t = Number(localStorage.getItem('gaiola_ultimo_uso') || 0);
      if (t && Date.now() - t > limite) {
        await G.sair(`Sessão encerrada depois de ${horas} h sem uso. Entre de novo.`);
        return true;
      }
      return false;
    };
    if (await checar()) return true;
    G.marcarUso(true);
    ['pointerdown', 'keydown'].forEach((ev) => window.addEventListener(ev, () => G.marcarUso(), { passive: true }));
    setInterval(checar, 60000);
    document.addEventListener('visibilitychange', () => { if (!document.hidden) checar(); });
    return false;
  };

  // ------------------------------------------------------------------
  // Tela de login (usuário + PIN de 6 números, teclado grande)
  // ------------------------------------------------------------------
  // Ícones do login (traço, herdam a cor do texto)
  const ICONE = {
    pessoa: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="8" r="4"/><path d="M4 21c1.5-4 4.5-6 8-6s6.5 2 8 6"/></svg>',
    cadeado: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="4" y="11" width="16" height="10" rx="2.5"/><path d="M8 11V8a4 4 0 0 1 8 0v3"/></svg>',
    olho: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/></svg>',
    olhoFechado: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 3l18 18"/><path d="M10.6 5.1A10.6 10.6 0 0 1 12 5c6.5 0 10 7 10 7a17 17 0 0 1-3.2 4.1M6.6 6.6C3.7 8.4 2 12 2 12s3.5 7 10 7c1.6 0 3-.4 4.3-1"/><path d="M9.9 9.9a3 3 0 0 0 4.2 4.2"/></svg>',
    seta: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6"/></svg>',
  };

  // titulo = onde a pessoa está entrando (ex.: "Admin", "Esmaltação 01"); a marca é sempre G.NOME
  G.telaLogin = (alvo, { titulo = '', subtitulo = 'Use seu usuário e o PIN de 6 números.', aoEntrar, extra = '', rodape = '' } = {}) => {
    const msg = sessionStorage.getItem('gaiola_msg_login');
    sessionStorage.removeItem('gaiola_msg_login');
    const toque = window.matchMedia('(pointer: coarse)').matches; // celular: teclado grande na tela
    const rotuloBtn = `Entrar ${ICONE.seta}`;
    alvo.innerHTML = `
      <div class="login-tela">
        <aside class="login-lado">
          <div class="login-logo"><div class="simbolo">${G.LOGO_SVG}</div><div class="nome">${G.esc(G.NOME)}<small>Tremps</small></div></div>
          <div class="login-chamada">
            <h2>Cada gaiola <span>rastreada</span>, da Produção à Expedição.</h2>
            <p>Encoste o celular na tag e fica registrado quem fez, quando e em qual setor. Sem papel e sem conta à mão.</p>
            <div class="login-fluxo">
              <span class="etapa-f" style="--c:#3b82f6"><i></i>Produção</span><span class="liga"></span>
              <span class="etapa-f" style="--c:#f59e0b"><i></i>Esmaltação</span><span class="liga"></span>
              <span class="etapa-f" style="--c:#22c55e"><i></i>Expedição</span>
            </div>
          </div>
          <div class="login-rodape">Tremps Artefatos de Arame</div>
        </aside>
        <div class="login-form">
          <div class="login-caixa">
            ${titulo ? `<div class="sobre">${G.esc(titulo)}</div>` : ''}
            <h1>Entrar</h1>
            <p class="sub">${G.esc(subtitulo)}</p>
            ${extra}
            <div class="aviso erro ${msg ? '' : 'oculto'}" id="lg-erro" role="alert" style="margin-bottom:14px">${G.esc(msg || '')}</div>
            <label class="campo-l" for="lg-usuario">
              <span class="rotulo">Usuário</span>
              <span class="caixa-in">${ICONE.pessoa}<input id="lg-usuario" autocomplete="username" autocapitalize="none" autocorrect="off" spellcheck="false" enterkeyhint="next" placeholder="seu usuário"></span>
            </label>
            <label class="campo-l" for="lg-pin" data-campo-pin>
              <span class="rotulo">PIN <small>6 números</small></span>
              <span class="caixa-in">${ICONE.cadeado}<input id="lg-pin" class="pin" type="password" inputmode="${toque ? 'none' : 'numeric'}" pattern="[0-9]*" maxlength="6" autocomplete="current-password" placeholder="••••••" enterkeyhint="go"><button type="button" class="olho" data-olho aria-label="Mostrar PIN">${ICONE.olho}</button></span>
              <span class="pin-barra" aria-hidden="true">${'<i></i>'.repeat(6)}</span>
            </label>
            <div class="teclado">
              ${[1, 2, 3, 4, 5, 6, 7, 8, 9].map((n) => `<button type="button" class="tecla" data-n="${n}">${n}</button>`).join('')}
              <button type="button" class="tecla fraca" data-limpar>Limpar</button>
              <button type="button" class="tecla" data-n="0">0</button>
              <button type="button" class="tecla fraca" data-apagar aria-label="Apagar">⌫</button>
            </div>
            <button class="btn btn-grande" id="lg-entrar">${rotuloBtn}</button>
            <p class="login-dica">Esqueceu o PIN? Peça um novo ao administrador.</p>
            ${rodape}
          </div>
        </div>
      </div>`;
    const usuario = G.$('#lg-usuario', alvo), inPin = G.$('#lg-pin', alvo), erro = G.$('#lg-erro', alvo), btn = G.$('#lg-entrar', alvo);
    const campoPin = G.$('[data-campo-pin]', alvo), barras = G.$$('.pin-barra i', alvo), olho = G.$('[data-olho]', alvo);
    let ocupado = false;
    const desenhar = () => barras.forEach((b, i) => b.classList.toggle('cheio', i < inPin.value.length));
    const mostrarErro = (m) => {
      erro.textContent = m;
      erro.classList.remove('oculto');
      campoPin.classList.remove('erro'); void campoPin.offsetWidth; campoPin.classList.add('erro');
      setTimeout(() => campoPin.classList.remove('erro'), 450);
    };
    const enviar = async () => {
      if (ocupado) return;
      ocupado = true;
      btn.disabled = true;
      btn.innerHTML = '<span class="carregando"></span> Entrando…';
      try {
        const eu = await G.entrar(usuario.value, inPin.value);
        aoEntrar && aoEntrar(eu);
      } catch (e) {
        mostrarErro(e.message);
        G.vibrar([60, 60, 60]);
        inPin.value = '';
        desenhar();
        if (!toque) inPin.focus();
      } finally {
        ocupado = false;
        btn.disabled = false;
        btn.innerHTML = rotuloBtn;
      }
    };
    // Só números, no máximo 6; com 6 entra sozinho
    inPin.addEventListener('input', () => {
      const v = inPin.value.replace(/[^0-9]/g, '').slice(0, 6);
      if (v !== inPin.value) inPin.value = v;
      desenhar();
      if (v.length === 6) enviar();
    });
    inPin.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); enviar(); } });
    usuario.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); if (toque) usuario.blur(); else inPin.focus(); } });
    olho.addEventListener('click', () => {
      const ver = inPin.type === 'password';
      inPin.type = ver ? 'text' : 'password';
      olho.innerHTML = ver ? ICONE.olhoFechado : ICONE.olho;
      olho.setAttribute('aria-label', ver ? 'Esconder PIN' : 'Mostrar PIN');
    });
    // Teclado grande (celular) escreve no mesmo campo
    G.$$('.tecla', alvo).forEach((b) =>
      b.addEventListener('click', () => {
        if (b.dataset.n != null) { if (inPin.value.length >= 6) return; inPin.value += b.dataset.n; }
        else if (b.hasAttribute('data-apagar')) inPin.value = inPin.value.slice(0, -1);
        else inPin.value = '';
        inPin.dispatchEvent(new Event('input'));
      })
    );
    btn.addEventListener('click', enviar);
    desenhar();
    setTimeout(() => usuario.focus(), 50);
  };

  // ------------------------------------------------------------------
  // Páginas e menu (cada perfil só vê o que pode)
  // ------------------------------------------------------------------
  G.PAGINAS = [
    { arq: 'gerencia.html', nome: 'Painel', perfis: ['gerencia', 'pcp'], pronta: true },
    { arq: 'folha.html', nome: 'Folha do dia', perfis: ['pcp', 'gerencia'], pronta: true },
    // Programação fora do menu por enquanto (04/12/2026: "no momento não vamos usar"). Voltar = pronta: true.
    { arq: 'pcp.html', nome: 'Programação', perfis: ['pcp', 'gerencia'], pronta: false },
    { arq: 'historico.html', nome: 'Histórico', perfis: ['pcp', 'gerencia'], pronta: true },
    { arq: 'perdas.html', nome: 'Perdas', perfis: ['pcp', 'gerencia'], pronta: true },
    { arq: 'relatorios.html', nome: 'Relatórios', perfis: ['pcp', 'gerencia'], pronta: true },
    { arq: 'telao.html', nome: 'Telão', perfis: ['gerencia'], pronta: true },
    { arq: 'admin.html', nome: 'Admin', perfis: [], pronta: true },
  ];
  G.podeVer = (eu, arq) => {
    const p = G.PAGINAS.find((x) => x.arq === arq);
    return !!p && G.temPerfil(eu, ...p.perfis);
  };
  G.paginasDe = (eu) => G.PAGINAS.filter((p) => p.pronta && G.temPerfil(eu, ...p.perfis));

  G.cabecalho = (alvo, { titulo, subtitulo = '', pagina = '', menu = true, eu = G.eu } = {}) => {
    const itens = menu && eu ? G.paginasDe(eu) : [];
    // Telas de PC: "Início" volta ao menu inicial (index.html); o logo também volta.
    const comInicio = menu && !!eu;
    const casa = '<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 10.5 12 3l9 7.5"/><path d="M5 9.5V20a1 1 0 0 0 1 1h4v-6h4v6h4a1 1 0 0 0 1-1V9.5"/></svg>';
    const marca = `<div class="logo">${G.LOGO_SVG}</div>
            <div class="titulos"><div class="t1">${G.esc(titulo)}</div>${subtitulo ? `<div class="t2">${G.esc(subtitulo)}</div>` : ''}</div>`;
    alvo.innerHTML = `
      <header class="topo">
        <div class="topo-faixa"></div>
        <div class="topo-linha">
          ${comInicio ? `<a class="topo-marca" href="./" title="Voltar ao início">${marca}</a>` : `<div class="topo-marca">${marca}</div>`}
          ${comInicio ? `<nav class="topo-menu"><a href="./" class="menu-inicio">${casa}<span>Início</span></a><span class="menu-sep" aria-hidden="true"></span>${itens.map((p) => `<a href="${p.arq}" class="${p.arq === pagina ? 'ativo' : ''}">${G.esc(p.nome)}</a>`).join('')}</nav>` : ''}
          ${eu ? `<div class="topo-usuario">
            <div class="nome">${G.esc(eu.nome)}<small>${eu.perfis.map((p) => G.PERFIS[p] || p).join(' · ')}</small></div>
            <button class="btn btn-pequeno" data-sair>Trocar usuário</button>
          </div>` : ''}
        </div>
      </header>`;
    const b = G.$('[data-sair]', alvo);
    if (b) b.addEventListener('click', () => G.sair());
  };

  // Página de PC/gerência: login + perfil. Retorna o usuário ou null (já desenhou a tela).
  G.abrirPagina = async ({ arq, titulo, cabecalho, conteudo, horasInativo = G.HORAS_INATIVO_PESSOAL }) => {
    let eu;
    try { eu = await G.carregarEu(); } catch (e) {
      conteudo.innerHTML = `<div class="pagina-estreita"><div class="aviso erro">${G.esc(e.message)}</div></div>`;
      return null;
    }
    if (!eu) {
      cabecalho.innerHTML = '';
      G.telaLogin(conteudo, { titulo, aoEntrar: () => location.reload() });
      return null;
    }
    if (horasInativo && (await G.vigiarInatividade(horasInativo))) return null;
    G.cabecalho(cabecalho, { titulo, pagina: arq, eu });
    if (!G.podeVer(eu, arq)) {
      const outras = G.paginasDe(eu);
      conteudo.innerHTML = `<div class="pagina-estreita"><div class="card pilha">
        <h2>Sem acesso a esta página</h2>
        <p class="muted">Seu usuário (${eu.perfis.map((p) => G.PERFIS[p]).join(', ')}) não pode abrir esta tela.</p>
        ${outras.length ? `<div class="linha">${outras.map((p) => `<a class="btn" href="${p.arq}">${G.esc(p.nome)}</a>`).join('')}</div>` : ''}
      </div></div>`;
      return null;
    }
    return eu;
  };

  // ------------------------------------------------------------------
  // Avisos e modais
  // ------------------------------------------------------------------
  G.toast = (msg, tipo = '', ms = 3200) => {
    let box = G.$('.toasts');
    if (!box) { box = G.el('<div class="toasts" aria-live="polite"></div>'); document.body.appendChild(box); }
    const t = G.el(`<div class="toast ${tipo}">${G.esc(msg)}</div>`);
    box.appendChild(t);
    setTimeout(() => t.remove(), ms);
  };

  let _modaisAbertos = 0;
  // botoes: [{ texto, classe, acao: async (m) => {...; return false para não fechar} }]
  G.modal = ({ titulo, corpo = '', botoes = [], largo = false, aoFechar } = {}) => {
    const fundo = G.el(`
      <div class="modal-fundo">
        <div class="modal ${largo ? 'largo' : ''}" role="dialog" aria-modal="true">
          <div class="modal-cab"><h2></h2><button class="btn btn-fantasma btn-pequeno" data-x aria-label="Fechar">✕</button></div>
          <div class="modal-corpo"><div class="aviso erro oculto" data-erro role="alert" style="margin-bottom:12px"></div><div data-conteudo></div></div>
          ${botoes.length ? '<div class="modal-rodape"></div>' : ''}
        </div>
      </div>`);
    G.$('h2', fundo).textContent = titulo || '';
    const conteudo = G.$('[data-conteudo]', fundo);
    if (typeof corpo === 'string') conteudo.innerHTML = corpo; else if (corpo) conteudo.appendChild(corpo);
    const caixaErro = G.$('[data-erro]', fundo);
    let fechado = false;
    const m = {
      el: fundo,
      corpo: conteudo,
      erro(msg) {
        caixaErro.textContent = msg || '';
        caixaErro.classList.toggle('oculto', !msg);
        if (msg) G.$('.modal-corpo', fundo).scrollTop = 0;
      },
      fechar() {
        if (fechado) return;
        fechado = true;
        fundo.remove();
        document.removeEventListener('keydown', esc);
        _modaisAbertos--;
        if (_modaisAbertos <= 0) { _modaisAbertos = 0; document.body.style.overflow = ''; }
        aoFechar && aoFechar();
      },
    };
    const rodape = G.$('.modal-rodape', fundo);
    botoes.forEach((b) => {
      const btn = G.el(`<button class="btn ${b.classe || ''}"></button>`);
      btn.textContent = b.texto;
      btn.addEventListener('click', async () => {
        if (!b.acao) return m.fechar();
        const txt = btn.textContent;
        G.$$('button', rodape).forEach((x) => (x.disabled = true));
        btn.innerHTML = '<span class="carregando"></span>';
        m.erro('');
        try {
          const r = await b.acao(m);
          if (r !== false) m.fechar();
        } catch (e) {
          m.erro(e.message);
        } finally {
          if (!fechado) { G.$$('button', rodape).forEach((x) => (x.disabled = false)); btn.textContent = txt; }
        }
      });
      rodape.appendChild(btn);
    });
    // Fecha só quando o toque COMEÇA e TERMINA no fundo (não fecha ao arrastar de dentro do modal)
    let inicioNoFundo = false;
    fundo.addEventListener('pointerdown', (e) => { inicioNoFundo = e.target === fundo; });
    fundo.addEventListener('click', (e) => { if (e.target === fundo && inicioNoFundo) m.fechar(); });
    G.$('[data-x]', fundo).addEventListener('click', () => m.fechar());
    const esc = (e) => { if (e.key === 'Escape' && fundo === G.$$('.modal-fundo').pop()) m.fechar(); };
    document.addEventListener('keydown', esc);
    document.body.appendChild(fundo);
    _modaisAbertos++;
    document.body.style.overflow = 'hidden';
    return m;
  };

  G.confirmar = (texto, { titulo = 'Confirmar', ok = 'Confirmar', perigo = false } = {}) =>
    new Promise((resolve) => {
      let r = false;
      G.modal({
        titulo,
        corpo: `<p>${G.esc(texto)}</p>`,
        botoes: [
          { texto: 'Voltar' },
          { texto: ok, classe: perigo ? 'btn-perigo' : 'btn-primario', acao: () => { r = true; } },
        ],
        aoFechar: () => resolve(r),
      });
    });

  // ------------------------------------------------------------------
  // Gaiolas: códigos e links
  // ------------------------------------------------------------------
  G.urlGaiola = (cod) => `${G.SITE_URL}/?g=${encodeURIComponent(cod)}`;
  G.urlAtivacao = (cod) => `${G.SITE_URL}/?ativar=${encodeURIComponent(cod)}`;
  // Aceita "ART-0001", "art 1", "1", ou o link completo da tag.
  G.codigoGaiola = (txt) => {
    if (!txt) return null;
    let t = String(txt).trim();
    try { const u = new URL(t); t = u.searchParams.get('g') || ''; } catch (_) {}
    const m = t.toUpperCase().replace(/\s+/g, '').match(/^(?:ART)?-?0*(\d{1,4})$/);
    if (!m || Number(m[1]) === 0) return null;
    return 'ART-' + m[1].padStart(4, '0');
  };

  // ------------------------------------------------------------------
  // NFC (Web NFC — Chrome no Android)
  // ------------------------------------------------------------------
  G.nfcSuportado = () => 'NDEFReader' in window;
  G.erroNFC = (e) => {
    const n = e && e.name;
    if (n === 'NotAllowedError') return new Error('Permita o uso do NFC para este site (toque no cadeado da barra de endereço).');
    if (n === 'NotSupportedError') return new Error('NFC desligado ou indisponível. Ligue o NFC nas configurações do celular.');
    if (n === 'AbortError') return null;
    if (n === 'NetworkError') return new Error('A tag saiu de perto antes de terminar. Encoste de novo e segure parado.');
    return new Error((e && e.message) || 'Erro no NFC.');
  };
  G.decodificarNDEF = (mensagem) => {
    const out = [];
    for (const r of mensagem.records) {
      let txt = null;
      try {
        if (r.recordType === 'url' || r.recordType === 'absolute-url') txt = new TextDecoder().decode(r.data);
        else if (r.recordType === 'text') txt = new TextDecoder(r.encoding || 'utf-8').decode(r.data);
      } catch (_) {}
      out.push({ tipo: r.recordType, texto: txt });
    }
    return out;
  };
  // Lê tags até chamar parar(). aoLer({ codigo, url, serial, registros, evento, leitor })
  G.lerNFC = ({ aoLer, aoErro }) => {
    const ctrl = new AbortController();
    const leitor = new NDEFReader();
    leitor
      .scan({ signal: ctrl.signal })
      .then(() => {
        leitor.onreading = (ev) => {
          const registros = G.decodificarNDEF(ev.message);
          const url = (registros.find((r) => r.texto) || {}).texto || null;
          aoLer && aoLer({ codigo: G.codigoGaiola(url), url, serial: ev.serialNumber || '', registros, evento: ev, leitor });
        };
        leitor.onreadingerror = () => aoErro && aoErro(new Error('Não consegui ler a tag. Encoste de novo e segure parado.'));
      })
      .catch((e) => { const er = G.erroNFC(e); if (er && aoErro) aoErro(er); });
    return { parar: () => ctrl.abort(), leitor };
  };

  // ------------------------------------------------------------------
  // QR code: gerar (SVG) e ler (câmera)
  // ------------------------------------------------------------------
  G.qrSVG = async (texto, ecl = 'M') => {
    if (!window.qrcode) await G.carregarScript(G.LIB.qrcode);
    const q = window.qrcode(0, ecl);
    q.addData(texto);
    q.make();
    return q.createSvgTag({ cellSize: 4, margin: 2, scalable: true });
  };
  // Motivo da câmera não abrir, em português (o nome técnico vai junto para diagnóstico).
  G.erroCamera = (e) => {
    const n = (e && e.name) || 'Erro';
    const ios = /iPhone|iPad|iPod/i.test(navigator.userAgent);
    const msg = {
      NotAllowedError: ios
        ? 'A câmera está bloqueada para este site. No iPhone: Ajustes › Safari › Câmera › Permitir (ou toque em "aA" na barra do Safari › Ajustes do Site › Câmera).'
        : 'A câmera está bloqueada para este site. Toque no cadeado ao lado do endereço › Permissões › Câmera › Permitir, e tente de novo.',
      SecurityError: 'O navegador não deixou abrir a câmera aqui. Abra o site direto no Chrome (Android) ou no Safari (iPhone).',
      NotReadableError: 'A câmera está sendo usada por outro app. Feche a câmera/outros apps e tente de novo.',
      AbortError: 'A câmera está sendo usada por outro app. Feche a câmera/outros apps e tente de novo.',
      NotFoundError: 'Nenhuma câmera encontrada neste aparelho.',
      OverconstrainedError: 'Não consegui usar a câmera traseira.',
    }[n] || 'Não consegui abrir a câmera.';
    return `${msg} Se não der, use "Tirar foto do QR". (${n})`;
  };

  // Lê o QR de uma FOTO (input de arquivo com capture). Plano B quando a câmera ao vivo não abre.
  G.lerQRFoto = async (arquivo) => {
    const url = URL.createObjectURL(arquivo);
    try {
      const img = new Image();
      img.src = url;
      await img.decode();
      const canvas = document.createElement('canvas');
      const ctx = canvas.getContext('2d', { willReadFrequently: true });
      // Tenta em alguns tamanhos: foto grande demais ou pequena demais atrapalha o leitor.
      for (const lado of [1200, 800, 1800]) {
        const esc = Math.min(1, lado / Math.max(img.naturalWidth, img.naturalHeight));
        canvas.width = Math.round(img.naturalWidth * esc); canvas.height = Math.round(img.naturalHeight * esc);
        ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
        if ('BarcodeDetector' in window) {
          try { const c = await new window.BarcodeDetector({ formats: ['qr_code'] }).detect(canvas); if (c[0]) return c[0].rawValue; } catch (_) {}
        }
        if (!window.jsQR) await G.carregarScript(G.LIB.jsqr);
        const d = ctx.getImageData(0, 0, canvas.width, canvas.height);
        const r = window.jsQR(d.data, d.width, d.height, { inversionAttempts: 'attemptBoth' });
        if (r) return r.data;
      }
      return null;
    } finally { URL.revokeObjectURL(url); }
  };

  // Abre a câmera dentro de `alvo` e chama aoLer(texto) uma vez.
  G.lerQR = async (alvo, aoLer) => {
    let parado = false, stream = null, timer = null;
    const parar = () => {
      parado = true;
      clearTimeout(timer);
      if (stream) stream.getTracks().forEach((t) => t.stop());
    };
    if (!window.isSecureContext) throw new Error('A câmera só abre no endereço com https://. Abra https://gaiolas.robotics100.com.br.');
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      throw new Error('Este navegador não abre a câmera. Se abriu pelo WhatsApp ou outro app, abra no Chrome (Android) ou no Safari (iPhone). Ou use "Tirar foto do QR".');
    }
    alvo.innerHTML = '<div class="camera"><video playsinline muted autoplay></video></div>';
    const video = G.$('video', alvo);
    try {
      try {
        // Resolução maior ajuda a ler QR pequeno ou na tela do PC (o padrão no Android é 640×480).
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment', width: { ideal: 1280 }, height: { ideal: 720 } }, audio: false });
      } catch (e1) {
        // Permissão negada não adianta repetir; outros erros: tenta qualquer câmera.
        if (e1 && (e1.name === 'NotAllowedError' || e1.name === 'SecurityError')) throw e1;
        stream = await navigator.mediaDevices.getUserMedia({ video: true, audio: false });
      }
    } catch (e) {
      alvo.innerHTML = '';
      throw new Error(G.erroCamera(e));
    }
    video.muted = true;
    video.srcObject = stream;
    await video.play().catch(() => {});
    // Foco automático contínuo, onde o celular deixa (vários Android abrem com foco fixo).
    try {
      const trilha = stream.getVideoTracks()[0];
      const cap = trilha.getCapabilities ? trilha.getCapabilities() : {};
      if (cap.focusMode && cap.focusMode.includes('continuous')) await trilha.applyConstraints({ advanced: [{ focusMode: 'continuous' }] });
    } catch (_) {}
    // Leitor nativo do navegador (Android) + jsQR SEMPRE juntos: em vários Android o
    // BarcodeDetector existe mas nunca acha nada (sem dar erro). Só ele = nunca lia.
    let detector = null;
    if ('BarcodeDetector' in window) {
      try {
        const formatos = window.BarcodeDetector.getSupportedFormats ? await window.BarcodeDetector.getSupportedFormats() : ['qr_code'];
        if (formatos.includes('qr_code')) detector = new window.BarcodeDetector({ formats: ['qr_code'] });
      } catch (_) {}
    }
    G.carregarScript(G.LIB.jsqr).catch(() => {});   // já vai baixando
    const canvas = document.createElement('canvas');
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    let quadro = 0;
    const passo = async () => {
      if (parado) return;
      try {
        let txt = null;
        if (video.readyState >= 2) {
          quadro++;
          if (detector) {
            try { const c = await detector.detect(video); if (c[0]) txt = c[0].rawValue; } catch (_) { detector = null; }
          }
          if (!txt && window.jsQR) {
            const w = video.videoWidth, h = video.videoHeight;
            if (w && h) {
              // alterna o tamanho: 800 px lê QR pequeno/longe, 480 px lê QR grande/perto
              const lado = quadro % 2 ? 800 : 480;
              const esc = Math.min(1, lado / Math.max(w, h));
              canvas.width = Math.round(w * esc); canvas.height = Math.round(h * esc);
              ctx.drawImage(video, 0, 0, canvas.width, canvas.height);
              const img = ctx.getImageData(0, 0, canvas.width, canvas.height);
              const r = window.jsQR(img.data, img.width, img.height, { inversionAttempts: quadro % 4 === 3 ? 'attemptBoth' : 'dontInvert' });
              if (r) txt = r.data;
            }
          }
        }
        if (txt && !parado) { parar(); aoLer(txt); return; }
      } catch (_) {}
      timer = setTimeout(passo, 180);
    };
    passo();
    return { parar };
  };

  // ------------------------------------------------------------------
  // Impressão de etiquetas de reserva (QR + código)
  // ------------------------------------------------------------------
  G.imprimirEtiquetas = async (codigos) => {
    let area = G.$('#area-impressao');
    if (!area) { area = G.el('<div id="area-impressao"></div>'); document.body.appendChild(area); }
    const itens = [];
    for (const c of codigos) {
      const svg = await G.qrSVG(G.urlGaiola(c), 'Q');
      itens.push(`<div class="etiqueta">${svg}<div><div class="cod">${G.esc(c)}</div><div class="sub">Tremps · Gaiola<br>Etiqueta QR<br>Ler pelo app</div></div></div>`);
    }
    area.innerHTML = `<div class="etiquetas">${itens.join('')}</div>`;
    document.body.classList.add('imprimindo');
    const limpar = () => { document.body.classList.remove('imprimindo'); window.removeEventListener('afterprint', limpar); };
    window.addEventListener('afterprint', limpar);
    setTimeout(() => window.print(), 50);
  };

  // ------------------------------------------------------------------
  // Fotos: reduz para ~1600 px em JPEG antes de enviar
  // ------------------------------------------------------------------
  G.reduzirImagem = async (arquivo, max = 1600, qualidade = 0.82) => {
    let img;
    try {
      img = await createImageBitmap(arquivo, { imageOrientation: 'from-image' });
    } catch (_) {
      img = await new Promise((ok, falha) => {
        const i = new Image();
        i.onload = () => ok(i);
        i.onerror = () => falha(new Error('Não consegui abrir a foto.'));
        i.src = URL.createObjectURL(arquivo);
      });
    }
    const w0 = img.width || img.naturalWidth, h0 = img.height || img.naturalHeight;
    const esc = Math.min(1, max / Math.max(w0, h0));
    const c = document.createElement('canvas');
    c.width = Math.round(w0 * esc);
    c.height = Math.round(h0 * esc);
    c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
    return new Promise((ok, falha) => c.toBlob((b) => (b ? ok(b) : falha(new Error('Não consegui preparar a foto.'))), 'image/jpeg', qualidade));
  };

  // Nomes digitados neste aparelho (quem fez / pré-inspeção), para sugerir de novo
  G.nomesRecentes = () => { try { return JSON.parse(localStorage.getItem('gaiola_nomes') || '[]'); } catch (_) { return []; } };
  G.guardarNomes = (...nomes) => {
    let l = G.nomesRecentes();
    nomes.filter(Boolean).forEach((n) => { l = [n].concat(l.filter((x) => x.toLowerCase() !== n.toLowerCase())); });
    localStorage.setItem('gaiola_nomes', JSON.stringify(l.slice(0, 40)));
  };

  // ------------------------------------------------------------------
  // PWA
  // ------------------------------------------------------------------
  G.registrarSW = () => {
    if (!('serviceWorker' in navigator)) return;
    if (location.protocol !== 'https:' && location.hostname !== 'localhost' && location.hostname !== '127.0.0.1') return;
    window.addEventListener('load', () => navigator.serviceWorker.register('sw.js').catch(() => {}));
  };
  G.registrarSW();
})();

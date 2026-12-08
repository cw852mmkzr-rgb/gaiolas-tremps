/* =====================================================================
   Gaiolas NFC — Tremps · celular (index.html)
   Rotas:  ?ativar=COD  pareamento
           ?g=TAG-NFC-1 (ou o antigo ART-0001) / ?ciclo=<id>  gaiola ou lote (ação ou visualização)
           ?tela=etiqueta  etiqueta azul (Esmaltação)
           (nada)  pendências do setor
   Regra de ouro: nunca mostrar sucesso sem a resposta do banco.
   ===================================================================== */
(function () {
  'use strict';
  const app = G.$('#app'), cab = G.$('#cab');
  const C = {
    eu: null, euCarregado: false, vigiando: false,
    tela: '', leitura: null,
    cad: null, cadEm: 0,
    canal: null, timerRT: null, timerPoll: null, timerTick: null,
    conhecidos: null, ultimaPend: null,
  };
  const params = () => new URLSearchParams(location.search);
  // Planilha do dia do Retrabalho no layout do papel FOC044 (troque aqui código/revisão do documento)
  const FOC044 = {
    titulo: 'RELATÓRIO DE INSPEÇÃO FINAL',
    rodape: 'FOC044 - REV 03 – 19/05/2025 (Armazenamento: SGQ; Proteção: Pasta; Recuperação: Por Data; Tempo de Retenção: 3 Meses; Disposição: Destruir)',
    linhasMinimas: 14,   // linhas da folha (as que sobram ficam em branco, como no papel)
  };
  const RECUSAVEIS = [
    ['cliente', 'Cliente'], ['codigo_peca', 'Cód. / Peça'], ['quantidade', 'Quantidade'],
    ['quem_fez', 'Quem fez a gaiola'], ['pre_inspecao_por', 'Pré-inspeção aprovado por'],
  ];
  // Pendências em vermelho (com som). Falta (pendente_justificativa) é só do Retrabalho, que tem fila
  // própria sem som; correcao_quantidade não existe mais (05/12/2026), fica só para lotes antigos.
  const VERMELHOS = ['correcao_producao', 'correcao_quantidade'];
  const inteiro = (v) => (/^\s*\d+\s*$/.test(String(v ?? '')) ? parseInt(v, 10) : NaN);

  // =================================================================
  // Base: cabeçalho, mensagens, navegação
  // =================================================================
  // Celular ADMIN (pedido 08/12/2026): faz todas as etapas bipando a tag e abre as telas do PC.
  // Só entra com usuário admin (sem conta interna). As abas escolhem de qual setor é a lista do início;
  // ao ler uma tag, abre a etapa em que o lote está (o banco registra no setor da etapa).
  const SETORES_ADM = ['producao', 'esmaltacao', 'expedicao', 'retrabalho'];
  const ehAdmDisp = () => (G.dispositivo() || {}).setor === 'admin';
  const admSetor = () => { const s = sessionStorage.getItem('gaiola_adm_setor'); return SETORES_ADM.includes(s) ? s : 'producao'; };
  const setorTela = () => { const d = G.dispositivo(); return d ? (d.setor === 'admin' ? admSetor() : d.setor) : null; };

  function aplicarSetor() {
    const s = setorTela();
    if (s) document.body.dataset.setor = s; else delete document.body.dataset.setor;
    document.body.classList.toggle('disp-admin', ehAdmDisp());
    G.$('meta[name="theme-color"]').setAttribute('content', s && G.SETORES[s] ? G.SETORES[s].cor : '#0a0d12');
  }

  function desenharCab(eu) {
    const d = G.dispositivo();
    G.cabecalho(cab, {
      titulo: d ? d.apelido : G.NOME,
      subtitulo: d ? (d.setor === 'admin' ? 'Celular Admin · todas as etapas' : 'Aparelho ' + G.daSetor(d.setor)) : (eu ? 'Início' : ''),
      menu: false,
      eu: G.ehCelular(eu) ? null : eu,   // celular pareado: sem nome de pessoa nem "Trocar usuário"
    });
  }

  function carregando(msg = '') {
    app.innerHTML = `<div class="tela-centro"><span class="carregando"></span>${msg ? `<p class="muted">${G.esc(msg)}</p>` : ''}</div>`;
  }

  function telaMensagem({ icone = '!', tipo = 'erro', titulo, texto = '', botoes = [] }) {
    app.innerHTML = `<div class="tela-centro">
      <div class="icone-grande ${tipo}">${icone}</div>
      <h1>${G.esc(titulo)}</h1>
      ${texto ? `<p class="muted" style="max-width:420px">${G.esc(texto)}</p>` : ''}
      <div class="acoes-rodape" style="width:100%;max-width:360px"></div>
    </div>`;
    const box = G.$('.acoes-rodape', app);
    botoes.forEach((b) => {
      const btn = G.el(`<button class="btn btn-grande ${b.classe || ''}"></button>`);
      btn.textContent = b.texto;
      btn.addEventListener('click', b.acao);
      box.appendChild(btn);
    });
  }

  // Tela de sucesso: só é chamada depois que o banco respondeu OK.
  // lote (opcional): o ciclo; aparece em cima com a PEÇA em destaque (G.cabecalhoLote) e
  // Gaiola/Lote/Peça/Cliente saem da lista de detalhes.
  function telaSucesso({ titulo, texto = '', detalhes = [], tipo = 'ok', lote = null }) {
    history.replaceState(null, '', location.pathname);
    C.tela = 'sucesso';
    window.scrollTo(0, 0);
    if (tipo === 'ok') { G.vibrar([80, 60, 160]); G.somFesta(); } else { G.vibrar([120, 80, 120]); G.bipe('ok'); }
    const det = lote ? detalhes.filter(([k]) => !['Gaiola', 'Lote', 'Peça', 'Cliente'].includes(k)) : detalhes;
    app.innerHTML = `<div class="tela-centro">
      <div class="icone-grande ${tipo === 'ok' ? 'ok' : 'erro'}">${tipo === 'ok' ? '✓' : '!'}</div>
      <h1>${G.esc(titulo)}</h1>
      ${texto ? `<p style="max-width:420px;font-weight:600">${G.esc(texto)}</p>` : ''}
      ${lote || det.length ? `<div class="card" style="text-align:left;width:100%;max-width:420px">
        ${lote ? G.cabecalhoLote(lote, { tamanho: 'medio' }) : ''}
        ${det.length ? `<dl class="dados" ${lote ? 'style="margin-top:12px"' : ''}>${det.map(([k, v]) => `<dt>${G.esc(k)}</dt><dd>${G.esc(v)}</dd>`).join('')}</dl>` : ''}
      </div>` : ''}
      <div class="acoes-rodape" style="width:100%;max-width:360px">
        ${semLeitura() ? '' : '<button class="btn btn-primario btn-grande" data-ler>Ler próxima gaiola</button>'}
        <button class="btn btn-grande ${semLeitura() ? 'btn-primario' : ''}" data-inicio>Voltar às pendências</button>
      </div>
    </div>`;
    const bl = G.$('[data-ler]', app);
    if (bl) bl.addEventListener('click', abrirLeitor);
    G.$('[data-inicio]', app).addEventListener('click', () => irPara(''));
    if (tipo === 'ok') festaOk(titulo);
  }

  // Tela verde cheia com o ✓ se desenhando (estilo "compra aprovada"), por cima da tela de
  // detalhes, que já está pronta embaixo. Some sozinha em 3,5 s (com som animado); tocar pula. Pedido 05/12/2026.
  function festaOk(titulo) {
    G.$$('.festa-ok').forEach((x) => x.remove());
    const el = G.el(`<div class="festa-ok" role="status" aria-live="polite">
      <svg class="festa-check" viewBox="0 0 120 120" aria-hidden="true">
        <circle class="festa-c" cx="60" cy="60" r="52"></circle>
        <path class="festa-v" d="M37 62 L53 78 L85 44"></path>
      </svg>
      <div class="festa-tit">${G.esc(titulo)}</div>
      <div class="festa-sub">Registrado</div>
    </div>`);
    document.body.appendChild(el);
    let saiu = false;
    const sair = () => {
      if (saiu) return;
      saiu = true;
      el.classList.add('saindo');
      setTimeout(() => el.remove(), 320);
    };
    el.addEventListener('click', sair);
    setTimeout(sair, 3500);
  }
  // Expedição e Retrabalho (computador ou celular) não leem gaiola: escolhem da lista.
  function semLeitura() { const d = G.dispositivo(); return !!(d && (d.setor === 'expedicao' || d.setor === 'retrabalho')); }

  function irPara(busca) {
    history.pushState(null, '', busca ? '?' + busca : location.pathname);
    rota();
  }
  window.addEventListener('popstate', () => rota());

  async function rota() {
    C.tela = '';
    C.aoMudar = null;
    pararNfcTrava();
    G.$$('.modal-fundo').forEach((m) => m.remove());
    document.body.style.overflow = '';
    aplicarSetor();
    const p = params();
    if (C.vincular) return telaVincular();
    if (p.get('ativar')) return telaAtivar(p.get('ativar'));

    carregando();
    if (!C.euCarregado) {
      try {
        C.eu = await G.carregarEu();
        // Celular pareado: entra sozinho com a conta do celular (sem usuário/PIN).
        // ...a não ser que alguém tenha entrado com o próprio usuário para ver o Início (modo pessoal).
        if (G.token() && !ehAdmDisp() && !G.ehCelular(C.eu)) {
          if (!(modoPessoal() && C.eu)) { sairModoPessoal(); C.eu = await entrarCelular(C.eu); }
        }
        if (G.ehCelular(C.eu) || ehAdmDisp()) sairModoPessoal();   // o Admin não tem "modo pessoal": já entra com o usuário   // desistiu do login: segue na tela do setor
        C.euCarregado = true;
      } catch (e) {
        desenharCab(null);
        const bloqueado = e.status === 403;
        // Aparelho bloqueado/excluído pelo admin: o pareamento deste navegador não vale mais.
        // Dá para esquecê-lo aqui e usar como navegador comum (login com usuário e PIN).
        const esquecer = () => { G.esquecerPareamento(); aplicarSetor(); C.eu = null; C.euCarregado = false; history.replaceState(null, '', location.pathname); rota(); };
        return telaMensagem({
          titulo: bloqueado ? 'Aparelho bloqueado' : 'Sem conexão',
          texto: bloqueado ? 'Este aparelho foi bloqueado ou excluído pelo administrador. Se ele não é mais de um setor, entre com usuário e PIN.' : e.message,
          botoes: bloqueado
            ? [{ texto: 'Entrar com usuário e PIN', classe: 'btn-primario', acao: esquecer }, { texto: 'Tentar de novo', acao: rota }]
            : [{ texto: 'Tentar de novo', classe: 'btn-primario', acao: rota }],
        });
      }
    }
    const eu = C.eu;
    if (eu && ehAdmDisp() && !(eu.perfis || []).includes('admin')) {
      desenharCab(null);
      return telaMensagem({
        titulo: 'Celular Admin',
        texto: `Este celular faz todas as etapas e só funciona com usuário administrador. ${eu.nome || 'Este usuário'} não é admin.`,
        botoes: [{ texto: 'Trocar usuário', classe: 'btn-primario', acao: () => G.sair() }],
      });
    }
    if (eu && !C.vigiando && !G.ehCelular(eu)) {   // celular pareado não sai por inatividade
      C.vigiando = true;
      if (await G.vigiarInatividade(G.token() ? G.HORAS_INATIVO_PAREADO : G.HORAS_INATIVO_PESSOAL)) return;
    }
    desenharCab(eu);
    window.scrollTo(0, 0);
    if (eu && G.token() && !['retrabalho', 'admin'].includes((G.dispositivo() || {}).setor)) iniciarAlarmes();   // Retrabalho e Admin não têm alarme
    if (eu) ligarRealtime();   // mudanças chegam ao vivo em qualquer tela, não só no início

    // Abriu pela notificação do alarme: conta como "Recebido"
    if (p.get('alarme')) {
      const idAlarme = Number(p.get('alarme'));
      const q = new URLSearchParams(location.search);
      q.delete('alarme');
      history.replaceState(null, '', q.toString() ? '?' + q : location.pathname);
      if (eu && G.token() && idAlarme) {
        G.rpc('gaiola_alarme_visto', { p_token: G.token(), p_id: idAlarme })
          .then(() => { G.toast('Alarme recebido.', 'ok'); verificarAlarmes(); }, () => {});
      }
    }

    if (p.has('g') || p.has('ciclo')) return telaLote({ gaiola: p.get('g'), ciclo: p.get('ciclo') }, eu);
    if (!eu) return G.token() ? telaEntrar() : telaSemPareamento();
    if (p.get('tela') === 'etiqueta') return telaEtiquetaAzul(eu);
    return telaInicio(eu);
  }

  // =================================================================
  // Pareamento e login
  // =================================================================
  // Troca a sessão pela conta do celular. Pareamento que não vale mais (401):
  // esquece e segue com quem estava logado (ou mostra a tela de parear).
  async function entrarCelular(euAntes) {
    carregando('Entrando com este celular…');
    try {
      return await G.entrarComoCelular();
    } catch (e) {
      if (e.status === 401) { G.esquecerPareamento(); aplicarSetor(); G.toast(e.message, 'erro'); return euAntes; }
      throw e;
    }
  }

  // Sem pareamento e sem ninguém logado: o login normal. Parear um celular de setor fica
  // só como um link discreto embaixo (no iPhone instalado é o único jeito de parear).
  function telaSemPareamento() { telaEntrar(); }
  // Menu inicial (quem entra com usuário e PIN, fora dos celulares de setor)
  const MENU_GRUPOS = [
    { nome: 'Acompanhamento', itens: ['gerencia.html', 'telao.html'] },
    { nome: 'Produção', itens: ['folha.html', 'pcp.html'] },
    { nome: 'Análise', itens: ['historico.html', 'perdas.html', 'relatorios.html'] },
    { nome: 'Administração', itens: ['admin.html'] },
  ];
  const svg = (d) => `<svg viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;
  const MENU_INFO = {
    'gerencia.html': { desc: 'Números do dia, funil e gaiolas em cada setor, ao vivo.', ic: svg('<rect x="3" y="3" width="7" height="9" rx="1.5"/><rect x="14" y="3" width="7" height="5" rx="1.5"/><rect x="14" y="12" width="7" height="9" rx="1.5"/><rect x="3" y="16" width="7" height="5" rx="1.5"/>') },
    'telao.html': { desc: 'Tela cheia para a TV da Expedição.', ic: svg('<rect x="2.5" y="4" width="19" height="13" rx="2"/><path d="M8 21h8M12 17v4"/>') },
    'folha.html': { desc: 'Lotes apontados no dia, fechamento e PDF oficial.', ic: svg('<path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5M9 13h6M9 17h6"/>') },
    'pcp.html': { desc: 'Estoque bruto e fila da Esmaltação.', ic: svg('<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M16 3v4M8 3v4M3 10h18"/>') },
    'historico.html': { desc: 'Tudo de uma gaiola ou lote: etapas, quem fez e quando.', ic: svg('<path d="M3 12a9 9 0 1 0 2.6-6.4L3 8"/><path d="M3 3v5h5M12 7v5l3 2"/>') },
    'perdas.html': { desc: 'Faltas por motivo, peça e cliente, e erros de etiqueta.', ic: svg('<path d="M3 7l6 6 4-4 8 8"/><path d="M21 11v6h-6"/>') },
    'relatorios.html': { desc: 'Produção por período, ranking, lead time, PDF e Excel.', ic: svg('<path d="M4 20V11M10 20V5M16 20v-6M2 20h20"/>') },
    'admin.html': { desc: 'Usuários, celulares, tags, cadastros e alertas.', ic: svg('<path d="M12 3l8 3v6c0 4.5-3.4 8.3-8 9-4.6-.7-8-4.5-8-9V6z"/><path d="M9 12l2 2 4-4"/>') },
  };

  // Início "claro editorial" (05/12/2026): saudação grande + resumo do dia, cartão verde do
  // Painel ao vivo e as telas em lista (não em cartões).
  function telaMenu(eu, voltarSetor = false) {
    const minhas = new Set(G.paginasDe(eu).map((p) => p.arq));
    const nomeDe = (arq) => (G.PAGINAS.find((p) => p.arq === arq) || {}).nome || arq;
    const h = Number(new Intl.DateTimeFormat('pt-BR', { timeZone: 'America/Sao_Paulo', hour: 'numeric', hourCycle: 'h23' }).format(new Date()));
    const saudacao = h < 12 ? 'Bom dia' : h < 18 ? 'Boa tarde' : 'Boa noite';
    const hojeTxt = new Intl.DateTimeFormat('pt-BR', { timeZone: 'America/Sao_Paulo', weekday: 'long', day: 'numeric', month: 'long' }).format(new Date());
    const grupos = MENU_GRUPOS.map((g) => ({ nome: g.nome, itens: g.itens.filter((a) => minhas.has(a)) })).filter((g) => g.itens.length);
    const d = voltarSetor ? G.dispositivo() : null;
    const temPainel = minhas.has('gerencia.html');
    app.innerHTML = `<div class="ini">
      ${d ? `<div class="faixa-voltar-setor"><span>Este celular é <strong>${G.esc(d.apelido)}</strong> (${G.esc(G.setorNome(d.setor))})</span>
        <button type="button" class="btn btn-primario" data-voltar-setor>◀ ${d.setor === 'admin' ? 'Voltar para as etapas (NFC)' : 'Voltar para a tela do setor (NFC)'}</button></div>` : ''}
      <header class="ini-hero">
        <div class="ini-hero-txt">
          <p class="ini-data">${G.esc(hojeTxt.charAt(0).toUpperCase() + hojeTxt.slice(1))}</p>
          <h1>${saudacao}, ${G.esc(String(eu.nome || '').split(' ')[0])}.<br><span class="ini-resumo" data-ini-resumo>Vendo como está o dia…</span></h1>
        </div>
        ${temPainel ? `<a class="ini-vivo" href="gerencia.html">
          <span class="ini-vivo-rot"><i aria-hidden="true"></i>Painel ao vivo</span>
          <strong data-ini-pecas>—</strong>
          <small data-ini-esm>&nbsp;</small>
          <span class="ini-vivo-ir">Abrir o painel →</span>
        </a>` : ''}
      </header>
      ${grupos.length ? `<nav class="ini-lista" aria-label="Telas">${grupos.map((g) => `<section class="ini-grupo">
        <h2>${G.esc(g.nome)}</h2>
        ${g.itens.map((a) => `<a class="ini-item" href="${a}">
          <span class="ini-ic">${(MENU_INFO[a] || {}).ic || ''}</span>
          <span class="ini-txt"><strong>${G.esc(nomeDe(a))}</strong><small>${G.esc((MENU_INFO[a] || {}).desc || '')}</small></span>
          <span class="ini-seta" aria-hidden="true">→</span>
        </a>`).join('')}
      </section>`).join('')}</nav>` : '<div class="aviso atencao">Seu usuário ainda não tem telas liberadas. Peça ao administrador.</div>'}
    </div>`;
    carregarResumoInicio();
  }

  // Números do dia para o Início (só leitura; se falhar, fica a frase neutra).
  async function carregarResumoInicio() {
    const hoje = G.hojeSP();
    const PEND = ['correcao_producao', 'correcao_quantidade', 'pendente_justificativa'];
    const resumo = G.$('[data-ini-resumo]', app);
    try {
      const cs = await G.q(G.sb.from('gaiola_ciclos').select('status, quantidade, data_apontamento')
        .or(`data_apontamento.eq.${hoje},status.in.(em_esmaltacao,${PEND.join(',')})`));
      const doDia = cs.filter((c) => c.data_apontamento === hoje && c.status !== 'cancelada');
      const pecas = doDia.reduce((t, c) => t + (c.quantidade || 0), 0);
      const esm = cs.filter((c) => c.status === 'em_esmaltacao').length;
      const pend = cs.filter((c) => PEND.includes(c.status)).length;
      if (!resumo || !resumo.isConnected) return;
      resumo.textContent = pend ? `${pend} ${pend === 1 ? 'coisa pede' : 'coisas pedem'} atenção.` : 'Tudo em dia por aqui.';
      resumo.classList.toggle('alerta', pend > 0);
      const bp = G.$('[data-ini-pecas]', app), be = G.$('[data-ini-esm]', app);
      if (bp) bp.textContent = `${G.fmtNum(pecas)} pç hoje`;
      if (be) be.textContent = `${doDia.length} ${doDia.length === 1 ? 'gaiola apontada' : 'gaiolas apontadas'} · ${esm} na esmaltação`;
    } catch (_) {
      if (resumo && resumo.isConnected) resumo.textContent = 'Escolha por onde começar.';
    }
  }


  async function telaAtivar(codigo) {
    desenharCab(null);
    const atual = G.dispositivo();
    const limparUrl = () => history.replaceState(null, '', location.pathname);
    if (atual && G.token()) {
      telaMensagem({
        icone: '?', tipo: 'info',
        titulo: 'Este celular já está pareado',
        texto: `Hoje ele é "${atual.apelido}" (${G.setorNome(atual.setor)}). Parear de novo troca o setor deste celular.`,
        botoes: [
          { texto: 'Parear de novo', classe: 'btn-primario', acao: () => ativar(codigo) },
          { texto: 'Manter como está', acao: () => { limparUrl(); rota(); } },
        ],
      });
      return;
    }
    ativar(codigo);

    async function ativar(cod) {
      carregando('Pareando o celular…');
      try {
        const r = await G.rpc('gaiola_ativar_dispositivo', { p_codigo: cod });
        G.salvarPareamento(r);
        // A partir de agora quem age é o celular: sai de qualquer login pessoal.
        try { await G.sb.auth.signOut({ scope: 'local' }); } catch (_) {}
        C.eu = null; C.euCarregado = false; C.vigiando = false;
        limparUrl();
        aplicarSetor();
        desenharCab(null);
        G.vibrar(120);
        telaMensagem({
          icone: '✓', tipo: 'ok',
          titulo: `Aparelho pareado: ${r.apelido}`,
          texto: r.setor === 'admin'
            ? 'Este é o celular ADMIN: faz todas as etapas (Produção, Esmaltação, Expedição e Retrabalho) bipando a tag e abre as telas do PC. Entre com seu usuário e PIN de administrador (fica salvo 4 h).'
            : r.setor === 'expedicao'
            ? 'Este aparelho agora é da Expedição. Não precisa de usuário nem PIN: as gaiolas para conferir aparecem na tela.'
            : r.setor === 'retrabalho'
              ? 'Este aparelho agora é do Retrabalho. Não precisa de usuário nem PIN: os lotes com falta para justificar aparecem na tela.'
              : `Este aparelho agora é da ${G.setorNome(r.setor)}. Não precisa de usuário nem PIN: ao ler a tag ou o QR da gaiola, ele já abre a etapa da ${G.setorNome(r.setor)}.`,
          botoes: [{ texto: 'Continuar', classe: 'btn-primario', acao: rota }],
        });
      } catch (e) {
        limparUrl();
        telaMensagem({ titulo: 'Não foi possível parear', texto: e.message, botoes: [{ texto: 'Continuar', acao: rota }] });
      }
    }
  }

  // Veio do app Android "Alarme Gaiolas" (botão "Abrir o app de etapas"): usa o MESMO pareamento
  // dele, então um código só serve para o alarme e para as etapas. O token vem depois do "#"
  // (nunca vai para a internet) e é tirado do endereço na hora.
  function telaVincular() {
    const v = C.vincular;
    const atual = G.dispositivo();
    const aplicar = async () => {
      C.vincular = null;
      G.salvarPareamento({ token: v.token, setor: v.setor, apelido: v.apelido });
      try { await G.sb.auth.signOut({ scope: 'local' }); } catch (_) {}
      C.eu = null; C.euCarregado = false; C.vigiando = false;
      aplicarSetor();
      desenharCab(null);
      telaMensagem({
        icone: '✓', tipo: 'ok',
        titulo: `Pareado: ${v.apelido}`,
        texto: `Este navegador agora usa o mesmo pareamento do app de alarme (${G.setorNome(v.setor)}). Não precisa de usuário nem PIN.`,
        botoes: [{ texto: 'Continuar', classe: 'btn-primario', acao: rota }],
      });
    };
    if (G.token() === v.token) { C.vincular = null; return rota(); }
    if (atual && G.token()) {
      desenharCab(null);
      return telaMensagem({
        icone: '?', tipo: 'info',
        titulo: 'Este navegador já está pareado',
        texto: `Hoje ele é "${atual.apelido}" (${G.setorNome(atual.setor)}). Trocar para o pareamento do app de alarme, "${v.apelido}" (${G.setorNome(v.setor)})?`,
        botoes: [
          { texto: 'Trocar', classe: 'btn-primario', acao: aplicar },
          { texto: 'Manter como está', acao: () => { C.vincular = null; rota(); } },
        ],
      });
    }
    aplicar();
  }

  function telaEntrar() {
    const d = G.dispositivo();
    // o login já mostra a marca; sem cabeçalho repetido em cima. No modo pessoal do celular do setor,
    // o topo vira um botão grande para voltar à tela do setor (NFC).
    cab.innerHTML = d && modoPessoal()
      ? `<div class="barra-voltar-setor"><button type="button" class="btn" data-voltar-setor>◀ Voltar para a tela do setor (NFC)</button></div>`
      : '';
    G.telaLogin(app, {
      titulo: d ? d.apelido : '',
      subtitulo: d ? (d.setor === 'admin' ? 'Celular Admin: entre com seu usuário e PIN de administrador.' : `Celular da ${G.setorNome(d.setor)}. Use seu usuário e o PIN de 6 números.`) : 'Use seu usuário e o PIN de 6 números.',
      aoEntrar: (eu) => {
        C.eu = eu; C.euCarregado = true;
        // Fora do celular de setor, quem entra sempre cai no menu inicial (mesmo vindo de um link de gaiola).
        if (!G.token()) history.replaceState(null, '', location.pathname);
        rota();
      },
      rodape: d
        ? ''
        : '<button type="button" class="login-parear" data-parear>Celular ou computador de setor? Parear este aparelho</button>',
    });
    const bp = G.$('[data-parear]', app);
    if (bp) bp.addEventListener('click', lerQRAtivacao);
  }

  // ---------------- Modo pessoal no celular do setor ----------------
  // Quem tem usuário (ex.: líder) entra com usuário e PIN para ver o Início (Painel, Folha…);
  // o pareamento continua guardado e "Voltar para a tela do setor" volta sem login.
  // Sair ou 4 h sem uso também voltam para a tela do setor.
  function modoPessoal() { return localStorage.getItem('gaiola_modo') === 'pessoal'; }
  function sairModoPessoal() { localStorage.removeItem('gaiola_modo'); }
  // O login pessoal fica guardado neste aparelho enquanto a pessoa volta para a tela do setor
  // (pedido 07/12/2026: "sempre pede senha e login"). Vale até 4 h sem uso; "Trocar usuário"
  // (G.sair) apaga. O celular só tem uma sessão por vez, então trocamos entre as duas.
  const CHAVE_PESSOAL = 'gaiola_sessao_pessoal';
  async function guardarSessaoPessoal() {
    try {
      const { data } = await G.sb.auth.getSession();
      const s = data && data.session;
      if (s && s.refresh_token) {
        localStorage.setItem(CHAVE_PESSOAL, JSON.stringify({ access_token: s.access_token, refresh_token: s.refresh_token, em: Date.now() }));
      }
    } catch (_) {}
  }
  async function retomarSessaoPessoal() {
    let g = null;
    try { g = JSON.parse(localStorage.getItem(CHAVE_PESSOAL) || 'null'); } catch (_) {}
    localStorage.removeItem(CHAVE_PESSOAL);   // um token de atualização só pode ser usado uma vez
    if (!g || !g.refresh_token || Date.now() - (g.em || 0) > G.HORAS_INATIVO_PAREADO * 3600000) return null;
    try {
      const { error } = await G.sb.auth.setSession({ access_token: g.access_token, refresh_token: g.refresh_token });
      if (error) return null;
      const eu = await G.carregarEu();
      return eu && !G.ehCelular(eu) ? eu : null;
    } catch (_) { return null; }
  }
  async function entrarModoPessoal() {
    localStorage.setItem('gaiola_modo', 'pessoal');
    carregando('Entrando…');
    const eu = await retomarSessaoPessoal();
    if (eu) {
      C.eu = eu; C.euCarregado = true; C.vigiando = false;
      G.marcarUso(true);
      history.replaceState(null, '', location.pathname);
      return rota();
    }
    telaEntrar();
  }
  async function voltarParaSetor() {
    if (ehAdmDisp()) { history.replaceState(null, '', location.pathname); return rota(); }   // Admin: só volta às etapas
    sairModoPessoal();
    // Não desloga no servidor (isso invalidaria o login guardado): só guarda e troca para a conta do celular.
    if (C.eu && !G.ehCelular(C.eu)) await guardarSessaoPessoal();
    C.eu = null; C.euCarregado = false; C.vigiando = false;
    history.replaceState(null, '', location.pathname);
    rota();
  }
  // Botões "Voltar para a tela do setor" (no Início e no login)
  document.addEventListener('click', (e) => { if (e.target.closest('[data-voltar-setor]')) voltarParaSetor(); });

  // =================================================================
  // Cadastros (listas com busca nos formulários)
  // =================================================================
  async function carregarCadastros(forcar) {
    if (!forcar && C.cad && Date.now() - C.cadEm < 5 * 60 * 1000) return C.cad;
    const [clientes, pecas, embalagens, motivos] = await Promise.all([
      G.q(G.sb.from('gaiola_clientes').select('nome').eq('ativo', true).order('nome')),
      G.q(G.sb.from('gaiola_pecas').select('codigo, descricao, cliente').eq('ativo', true).order('codigo')),
      G.q(G.sb.from('gaiola_embalagens').select('*').eq('ativo', true).order('codigo')),
      G.q(G.sb.from('gaiola_motivos').select('*').eq('ativo', true).order('ordem').order('nome')),
    ]);
    C.cad = { clientes, pecas, embalagens, motivos };
    C.cadEm = Date.now();
    G.$('#dl-cli').innerHTML = clientes.map((c) => `<option value="${G.esc(c.nome)}">`).join('');
    listaPecas('');
    G.$('#dl-nomes').innerHTML = G.nomesRecentes().map((n) => `<option value="${G.esc(n)}">`).join('');
    return C.cad;
  }
  // Peças do cliente escolhido primeiro
  function listaPecas(cliente) {
    if (!C.cad) return;
    const cli = (cliente || '').trim().toUpperCase();
    const ord = C.cad.pecas.slice().sort((a, b) => {
      const pa = a.cliente && a.cliente.toUpperCase() === cli ? 0 : 1, pb = b.cliente && b.cliente.toUpperCase() === cli ? 0 : 1;
      return pa - pb || a.codigo.localeCompare(b.codigo);
    });
    G.$('#dl-pec').innerHTML = ord.map((p) => `<option value="${G.esc(p.codigo)}">${G.esc([p.descricao, p.cliente].filter(Boolean).join(' · '))}</option>`).join('');
  }
  // Escolher a peça preenche o cliente (se vazio); trocar o cliente reordena as peças.
  function ligarClientePeca(raiz) {
    const cli = G.$('[data-f="cliente"]', raiz), pec = G.$('[data-f="codigo_peca"]', raiz);
    if (!cli || !pec) return;
    cli.addEventListener('change', () => listaPecas(cli.value));
    pec.addEventListener('change', () => {
      pec.value = pec.value.trim().toUpperCase();
      const p = C.cad && C.cad.pecas.find((x) => x.codigo === pec.value);
      if (p && p.cliente && !cli.value.trim()) cli.value = p.cliente;
    });
    listaPecas(cli.value);
  }

  // =================================================================
  // Ler gaiola: NFC, digitar código ou QR da etiqueta de reserva
  // =================================================================
  function abrirLeitor() {
    pararNfcTrava();   // um leitor NFC por vez
    let nfc = null, cam = null;
    const pararTudo = () => { nfc && nfc.parar(); cam && cam.parar(); nfc = cam = null; };
    const corpo = G.el(`<div class="pilha">
      ${G.nfcSuportado()
        ? `<div class="leitor-nfc"><div class="onda">NFC</div><strong>Encoste o celular na tag da gaiola</strong><span class="muted pequeno" data-nfc-status>Aguardando a tag…</span></div>`
        : `<div class="aviso atencao">Este navegador não lê NFC (só o Chrome no Android). Digite o código ou leia o QR.</div>`}
      <div data-camera></div>
      <label class="campo"><span>Ou digite o número da gaiola</span>
        <div class="linha" style="flex-wrap:nowrap">
          <input class="input" data-cod inputmode="numeric" placeholder="Ex.: 12 ou TAG-NFC-12" autocomplete="off">
          <button class="btn btn-primario" data-abrir>Abrir</button>
        </div>
      </label>
      <button class="btn btn-bloco" data-qr>Ler QR da etiqueta de reserva</button>
      ${BOTAO_FOTO_QR}
    </div>`);
    const m = G.modal({ titulo: 'Ler gaiola', corpo, aoFechar: pararTudo });
    // via: 'nfc' | 'qr' | 'digitado' — só NFC e QR provam que a gaiola está na mão
    const abrir = (cod, via, serial) => {
      C.leitura = { codigo: cod, via, serial: serial || '', em: Date.now() };
      pararTudo();
      m.fechar();
      G.vibrar(60);
      irPara('g=' + encodeURIComponent(cod));
    };
    if (G.nfcSuportado()) {
      const st = G.$('[data-nfc-status]', corpo);
      nfc = G.lerNFC({
        aoLer: ({ codigo, serial }) => {
          if (codigo) abrir(codigo, 'nfc', serial);
          else { st.textContent = 'Esta tag não tem código de gaiola.'; G.vibrar([60, 60, 60]); }
        },
        aoErro: (e) => { st.textContent = e.message; },
      });
    }
    const input = G.$('[data-cod]', corpo);
    const tentar = () => {
      const cod = G.codigoGaiola(input.value);
      if (!cod) return m.erro('Código inválido. Digite o número da gaiola (ex.: 12).');
      abrir(cod, 'digitado');
    };
    G.$('[data-abrir]', corpo).addEventListener('click', tentar);
    input.addEventListener('keydown', (e) => { if (e.key === 'Enter') tentar(); });
    const btnQR = G.$('[data-qr]', corpo);
    btnQR.addEventListener('click', async () => {
      btnQR.classList.add('oculto');
      m.erro('');
      try {
        cam = await G.lerQR(G.$('[data-camera]', corpo), (txt) => {
          const cod = G.codigoGaiola(txt);
          if (cod) abrir(cod, 'qr');
          else { m.erro('Esse QR não é de uma gaiola.'); btnQR.classList.remove('oculto'); }
        });
      } catch (e) { m.erro(e.message); btnQR.classList.remove('oculto'); }
    });
    ligarFotoQR(corpo, m, (txt) => {
      const cod = G.codigoGaiola(txt);
      if (!cod) return m.erro('Esse QR não é de uma gaiola.');
      abrir(cod, 'qr');
    });
  }

  // Tela que pede a gaiola na mão: se o NFC já foi permitido, fica escutando sozinho.
  // Caso comum: a tag abriu o site pelo Android -> basta afastar e encostar de novo.
  async function nfcNaTrava(gaiola) {
    pararNfcTrava();
    if (!G.nfcSuportado() || !gaiola) return;
    try {
      const p = await navigator.permissions.query({ name: 'nfc' });
      if (p.state !== 'granted') return;   // 1ª vez: precisa do toque no botão para pedir permissão
    } catch (_) { return; }
    const caixa = G.$('[data-ler-tag]', app);
    if (!caixa) return;
    caixa.insertAdjacentHTML('beforebegin', '<div class="leitor-nfc" data-nfc-trava><div class="onda">NFC</div><strong>Afaste e encoste o celular na tag de novo</strong><span class="muted pequeno" data-nfc-status>Aguardando a tag…</span></div>');
    const st = G.$('[data-nfc-trava] [data-nfc-status]', app);
    C.nfcTrava = G.lerNFC({
      aoLer: ({ codigo, serial }) => {
        if (codigo === gaiola) {
          pararNfcTrava();
          C.leitura = { codigo, via: 'nfc', serial: serial || '', em: Date.now() };
          G.vibrar(60);
          rota();
        } else if (st) {
          st.textContent = codigo ? `Essa tag é da ${codigo}, não da ${gaiola}.` : 'Esta tag não tem código de gaiola.';
          G.vibrar([60, 60, 60]);
        }
      },
      aoErro: (e) => { if (st) st.textContent = e.message; },
    });
  }
  function pararNfcTrava() { if (C.nfcTrava) { C.nfcTrava.parar(); C.nfcTrava = null; } }

  // Plano B: foto do QR tirada na hora (abre a câmera do celular, não a galeria).
  // Serve quando a câmera ao vivo não abre no navegador.
  const BOTAO_FOTO_QR = `<label class="btn btn-bloco" style="cursor:pointer">Câmera não abriu? Tirar foto do QR
      <input type="file" accept="image/*" capture="environment" data-foto-qr style="display:none"></label>`;
  function ligarFotoQR(corpo, m, aoLer) {
    const input = G.$('[data-foto-qr]', corpo);
    input.addEventListener('change', async () => {
      const f = input.files && input.files[0];
      input.value = '';
      if (!f) return;
      m.erro('');
      const rot = input.parentElement.firstChild;
      const antes = rot.textContent;
      rot.textContent = 'Lendo a foto… ';
      try {
        const txt = await G.lerQRFoto(f);
        if (!txt) return m.erro('Não achei o QR na foto. Tire de novo, mais perto e com o QR inteiro e reto.');
        aoLer(txt);
      } catch (e) { m.erro('Não consegui ler a foto: ' + e.message); }
      finally { rot.textContent = antes; }
    });
  }

  // Parear lendo o QR de dentro do app. Necessário no iPhone: o app instalado na tela
  // inicial não enxerga o que foi feito no Safari, então a câmera do celular não serve.
  function lerQRAtivacao() {
    let cam = null, fechado = false;
    const pc = !window.matchMedia('(pointer: coarse)').matches;   // computador: sem câmera, digita o código
    const corpo = G.el(`<div class="pilha">
      <label class="campo" style="margin:0"><span>Código de ativação</span>
        <div class="linha" style="flex-wrap:nowrap">
          <input class="input input-grande mono" data-codigo maxlength="12" autocomplete="off" autocapitalize="characters" spellcheck="false" placeholder="Ex.: 3F9A1C07B2" style="text-transform:uppercase">
          <button class="btn btn-primario" type="button" data-parear-cod>Parear</button>
        </div>
        <small>Aparece em Admin › Celulares, embaixo do QR, depois de "Gerar QR de ativação".</small>
      </label>
      <div class="${pc ? 'oculto' : ''}" data-cam-box>
        <p class="muted">Ou aponte a câmera para o QR de ativação.</p>
        <div data-camera></div>
        ${BOTAO_FOTO_QR}
      </div>
      ${pc ? '<button class="btn btn-fantasma btn-pequeno" type="button" data-usar-cam>Usar a câmera para ler o QR</button>' : ''}
    </div>`);
    const m = G.modal({ titulo: 'Parear este aparelho', corpo, aoFechar: () => { fechado = true; cam && cam.parar(); cam = null; } });
    const codigoAtivacao = (txt) => {
      let cod = null;
      try { cod = new URL(txt).searchParams.get('ativar'); } catch (_) {}
      if (!cod) { const r = /[?&]ativar=([^&#\s]+)/.exec(txt); if (r) cod = decodeURIComponent(r[1]); }
      if (!cod) m.erro(G.codigoGaiola(txt) ? 'Esse QR é de uma gaiola. Leia o QR de ativação do celular.' : 'Esse QR não é de ativação.');
      return cod;
    };
    const parear = (cod) => {
      cam && cam.parar(); cam = null;
      m.fechar();
      G.vibrar(60);
      irPara('ativar=' + encodeURIComponent(cod));
    };
    const iniciar = () => {
      if (fechado) return;
      G.lerQR(G.$('[data-camera]', corpo), (txt) => {   // o leitor para sozinho depois de ler
        const cod = codigoAtivacao(txt);
        if (!cod) { G.vibrar([60, 60, 60]); setTimeout(iniciar, 1500); return; }   // volta a ler
        parear(cod);
      }).then((c) => { if (fechado) c.parar(); else cam = c; }, (e) => m.erro(e.message));
    };
    if (pc) {
      G.$('[data-usar-cam]', corpo).addEventListener('click', (ev) => { ev.currentTarget.remove(); G.$('[data-cam-box]', corpo).classList.remove('oculto'); iniciar(); });
    } else iniciar();
    ligarFotoQR(corpo, m, (txt) => { const cod = codigoAtivacao(txt); if (cod) parear(cod); });
    const inCod = G.$('[data-codigo]', corpo);
    const porCodigo = () => {
      const cod = inCod.value.trim().toUpperCase().replace(/[^0-9A-Z]/g, '');
      if (cod.length < 6) return m.erro('Digite o código de ativação que aparece no Admin.');
      parear(cod);
    };
    G.$('[data-parear-cod]', corpo).addEventListener('click', porCodigo);
    inCod.addEventListener('keydown', (e) => { if (e.key === 'Enter') porCodigo(); });
    if (pc) setTimeout(() => inCod.focus(), 50);
  }

  // Se a gaiola foi lida por NFC, o UID da tag tem que ser o cadastrado.
  async function conferirTag(cod) {
    const l = C.leitura;
    C.leitura = null;
    if (!l || l.via !== 'nfc' || l.codigo !== cod || !l.serial || Date.now() - l.em > 120000) return null;
    try {
      const g = await G.q(G.sb.from('gaiolas').select('tag_uid').eq('codigo', cod).maybeSingle());
      if (g && g.tag_uid && g.tag_uid.toLowerCase() !== l.serial.toLowerCase()) {
        return `A tag lida não é a tag cadastrada da ${cod}. Nada pode ser registrado com ela. Avise o administrador (a tag pode ter sido trocada ou copiada).`;
      }
    } catch (_) {}
    return null;
  }

  // =================================================================
  // Início: pendências do setor (Realtime)
  // =================================================================
  async function telaInicio(eu) {
    const token = G.token();
    const paginas = G.paginasDe(eu);
    const linksPaginas = paginas.length
      ? `<div class="card pilha" style="margin-top:16px"><h2>Suas telas</h2><div class="linha">${paginas.map((p) => `<a class="btn" href="${p.arq}">${G.esc(p.nome)}</a>`).join('')}</div></div>`
      : '';

    // Fora dos celulares de setor (PC, celular pessoal): só o menu das telas.
    // Ler gaiola / parear / etapas ficam só nos celulares pareados.
    if (!token) return telaMenu(eu);
    if (modoPessoal() && !G.ehCelular(eu) && !ehAdmDisp()) return telaMenu(eu, true);
    if (ehAdmDisp() && new URLSearchParams(location.search).get('tela') === 'menu') { C.tela = 'menu'; return telaMenu(eu, true); }

    let ator;
    try {
      ator = await G.rpc('gaiola_meu_setor', { p_token: token });
    } catch (e) {
      if (/não está pareado/i.test(e.message)) { G.esquecerPareamento(); aplicarSetor(); desenharCab(eu); }
      return telaMensagem({
        titulo: /bloqueado/i.test(e.message) ? 'Celular bloqueado' : 'Sem acesso neste celular',
        texto: e.message,
        botoes: [
          { texto: 'Trocar usuário', classe: 'btn-primario', acao: () => G.sair() },
          { texto: 'Tentar de novo', acao: rota },
        ],
      });
    }
    G.salvarPareamento({ token, setor: ator.setor, apelido: ator.apelido });
    aplicarSetor();
    desenharCab(eu);
    const adm = ator.setor === 'admin';
    const s = adm ? admSetor() : ator.setor;
    if (s !== 'retrabalho') document.body.classList.remove('ret-folha');
    const tituloLista = { producao: 'Aguardando liberação do jateamento', esmaltacao: 'Disponíveis para esmaltar', expedicao: 'Gaiolas para conferir', retrabalho: 'Fila do retrabalho — faltas para justificar' }[s];
    const dica = {
      expedicao: 'Toque na gaiola da lista para confirmar a chegada ou avisar se teve algo errado.',
      retrabalho: 'Só o que sobrou da falta depois de abater o retrabalho apontado hoje. Toque no lote para justificar.',
    }[s];
    app.innerHTML = `
      <div class="faixa-setor"><div class="faixa-setor-txt"><div class="t1">${adm ? 'ADMIN · ' : ''}${G.esc(G.setorNome(s).toUpperCase())}</div><div class="t2">${G.esc(ator.apelido)}${eu.nome && eu.nome !== ator.apelido ? ' · ' + G.esc(eu.nome) : ''}</div></div>
        <button type="button" class="btn faixa-inicio" data-ir-inicio title="${adm ? 'Telas do PC (Painel, Folha, Histórico, Admin…)' : 'Início / outras telas (entrar com usuário e PIN)'}"><svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 10.5 12 3l9 7.5"/><path d="M5 9.5V20a1 1 0 0 0 1 1h4v-6h4v6h4a1 1 0 0 0 1-1V9.5"/></svg>${adm ? 'Telas do PC' : 'Início'}</button></div>
      ${adm ? `<nav class="adm-setores" aria-label="Etapas">${SETORES_ADM.map((x) => `<button type="button" data-adm-setor="${x}" class="${x === s ? 'ativo' : ''}" style="--cor:${G.SETORES[x].cor}" aria-pressed="${x === s}">${G.esc(G.setorNome(x))}</button>`).join('')}</nav>` : ''}
      <div class="pagina-estreita">
        ${adm ? '<p class="muted pequeno adm-dica">Bipe a tag de qualquer gaiola: abre a etapa em que o lote está. As abas só mudam a lista de baixo.</p>' : ''}
        <div data-alarmes-card></div>
        <div data-alertas></div>
        ${s === 'retrabalho' ? `<div class="ret-abas" role="tablist">
            <button type="button" role="tab" data-ret-aba="apontar">Apontar defeitos</button>
            <button type="button" role="tab" data-ret-aba="faltas">Faltas para justificar <b data-ret-nfaltas></b></button>
          </div>
          <div data-ret-apontar></div>` : ''}
        <div data-painel-lista>
        ${adm || !dica ? '<button class="btn btn-primario btn-grande" data-ler style="min-height:84px;font-size:1.35rem;margin-top:4px">Ler gaiola</button>' : ''}
        ${dica ? `<p class="muted" style="margin:${adm ? '10px' : '4px'} 0 0">${G.esc(dica)}</p>` : ''}
        ${adm ? cardBuscaLoteAdmin() : ''}
        ${s === 'esmaltacao' ? '<button class="btn btn-grande" data-etiqueta style="margin-top:10px">Registrar etiqueta azul</button>' : ''}
        ${s === 'esmaltacao' ? '<div data-fila-box class="oculto"><div class="titulo-secao">Fila do PCP para hoje</div><div class="card fila-pcp" data-fila></div></div>' : ''}
        <div class="titulo-secao"><span>${G.esc(tituloLista)}</span><span data-total></span></div>
        <div data-lista></div>
        <div class="lista-vazia oculto" data-vazio>${s === 'retrabalho' ? 'Nenhuma falta para justificar agora.' : 'Nada esperando neste setor agora.'}</div>
        <div class="aviso erro oculto" data-erro-pend style="margin-top:12px"></div>
        </div>
        ${s === 'esmaltacao' ? '<div data-enviados-box class="oculto"><div class="titulo-secao"><span>Avisos que este setor mandou hoje</span></div><div data-enviados></div></div>' : ''}
        ${linksPaginas}
        <div class="rodape-aparelho"><button type="button" class="btn btn-fantasma btn-pequeno" data-desparear>Desparear este aparelho</button></div>
      </div>`;
    G.$('[data-desparear]', app).addEventListener('click', G.desparearAparelho);
    G.$('[data-ir-inicio]', app).addEventListener('click', adm ? () => irPara('tela=menu') : entrarModoPessoal);
    if (adm) ligarBuscaLoteAdmin();
    G.$$('[data-adm-setor]', app).forEach((b) => b.addEventListener('click', () => {
      sessionStorage.setItem('gaiola_adm_setor', b.dataset.admSetor);
      G.vibrar(20);
      telaInicio(eu);
    }));
    const bl = G.$('[data-ler]', app);
    if (bl) bl.addEventListener('click', abrirLeitor);
    const be = G.$('[data-etiqueta]', app);
    if (be) be.addEventListener('click', () => irPara('tela=etiqueta'));
    C.tela = 'inicio';
    C.conhecidos = null;
    C.ultimaPend = null;
    if (!adm) cardAlarmes(G.$('[data-alarmes-card]', app), s);
    if (s === 'retrabalho') telaRetrabalho();
    await carregarPendencias();
    carregarEnviados(s);
    ligarRealtime();
  }

  // =================================================================
  // RETRABALHO — apontar defeitos em tempo real na própria folha FOC044 (07–08/12/2026)
  //   A tela é a folha do papel "RELATÓRIO DE INSPEÇÃO FINAL": cabeçalho com o logo, o nome
  //   dos defeitos e os números (16, 17 … 26, 27), uma linha por código de peça. Tocar na casa
  //   (código × defeito) soma +1 peça; segurar a casa lança várias. 26 (Total de Rejeição) e
  //   27 (Total Esmaltação) são calculados. Os apontamentos formam o saldo do dia, que o banco usa
  //   para abater a falta dos lotes na Expedição (sql/retrabalho_saldo.sql).
  // =================================================================
  const R = { defeitos: [], apont: [], lotes: [], timer: null, canal: null, ultimaLinha: '', editar: false };   // modo "casas viram campos" desligado (08/12: botões tirados); corrigir = link do painel do +
  const normPeca = (s) => String(s || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
  const chaveExtras = () => 'gaiola_ret_codigos_' + G.hojeSP();   // códigos adicionados à mão hoje
  const extrasRet = () => { try { return JSON.parse(localStorage.getItem(chaveExtras()) || '[]'); } catch (_) { return []; } };

  function telaRetrabalho() {
    const box = G.$('[data-ret-apontar]', app);
    if (!box) return;
    box.innerHTML = `
      <div class="foc-painel">
        <div class="foc-p-cab">
          <div class="foc-p-tit">${G.esc(FOC044.titulo)}</div>
          <div class="foc-p-data">Data: <b>${G.fmtData(G.hojeSP())}</b></div>
        </div>
        <div class="foc-p-wrap" data-ret-tab><div class="vazio"><span class="carregando"></span></div></div>
        <div class="foc-p-add">
          <input class="input" data-ret-cod list="dl-pec" placeholder="Adicionar um código na folha" autocomplete="off" autocapitalize="characters">
          <button class="btn" type="button" data-ret-usar>+ Código</button>
        </div>
        <div class="foc-p-rodape">${G.esc(FOC044.rodape)}</div>
      </div>
      <p class="muted pequeno foc-p-dica" data-ret-dica></p>
      <div class="foc-p-acoes">
        <button class="btn" type="button" data-ret-imprimir>Imprimir / PDF</button>
      </div>
      <div class="foc-p-saldo muted pequeno" data-ret-saldo></div>`;
    G.$$('[data-ret-aba]', app).forEach((b) => b.addEventListener('click', () => mostrarAbaRet(b.dataset.retAba)));
    mostrarAbaRet(sessionStorage.getItem('gaiola_ret_aba') || 'apontar');
    const inp = G.$('[data-ret-cod]', box);
    const usar = () => {
      const v = inp.value.trim().toUpperCase();
      if (!v) return;
      const ex = extrasRet();
      if (!ex.some((c) => normPeca(c) === normPeca(v))) { ex.push(v); localStorage.setItem(chaveExtras(), JSON.stringify(ex)); }
      R.ultimaLinha = normPeca(v);
      inp.value = '';
      desenharRet();
    };
    G.$('[data-ret-usar]', box).addEventListener('click', usar);
    inp.addEventListener('keydown', (e) => { if (e.key === 'Enter') usar(); });
    G.$('[data-ret-imprimir]', box).addEventListener('click', imprimirFoc044);
    ligarCasasRet(G.$('[data-ret-tab]', box));
    carregarCadastros().catch(() => {});   // datalist de peças (dl-pec)
    carregarRet();
    if (!R.canal) {
      R.canal = G.sb.channel('gaiolas-retrabalho')
        .on('postgres_changes', { event: '*', schema: 'public', table: 'gaiola_retrabalho_apont' }, () => agendarRet())
        .on('postgres_changes', { event: '*', schema: 'public', table: 'gaiola_ciclos' }, () => agendarRet())
        .subscribe();
    }
  }
  function mostrarAbaRet(aba) {
    sessionStorage.setItem('gaiola_ret_aba', aba);
    G.$$('[data-ret-aba]', app).forEach((b) => { b.classList.toggle('ativo', b.dataset.retAba === aba); b.setAttribute('aria-selected', b.dataset.retAba === aba); });
    const ap = G.$('[data-ret-apontar]', app), li = G.$('[data-painel-lista]', app);
    if (ap) ap.classList.toggle('oculto', aba !== 'apontar');
    if (li) li.classList.toggle('oculto', aba !== 'faltas');
    document.body.classList.toggle('ret-folha', aba === 'apontar');   // a folha usa a largura toda
  }
  function agendarRet() { clearTimeout(R.timer); R.timer = setTimeout(() => { if (G.$('[data-ret-apontar]', app)) carregarRet(); }, 400); }

  async function carregarRet() {
    const hoje = G.hojeSP(), ini = G.inicioDia(hoje);
    try {
      const [defs, apont, lotes] = await Promise.all([
        G.q(G.sb.from('gaiola_defeitos').select('id, codigo, nome, ordem').eq('ativo', true).order('ordem').order('codigo')),
        G.q(G.sb.from('gaiola_retrabalho_apont').select('id, codigo_peca, defeito_id, quantidade, consumido, criado_em').eq('data', hoje).order('criado_em')),
        G.q(G.sb.from('gaiola_ciclos').select('id, codigo_peca, cliente, quantidade, status, esmaltacao_em')
          .neq('status', 'cancelada').or(`status.in.(em_esmaltacao,aguardando_embalagem),esmaltacao_em.gte.${ini}`)),
      ]);
      R.defeitos = defs; R.apont = apont; R.lotes = lotes;
    } catch (e) {
      const t = G.$('[data-ret-tab]', app);
      if (t && !R.defeitos.length) t.innerHTML = `<div class="aviso erro">${G.esc(e.message === G.SEM_REDE ? 'Sem conexão — não consegui carregar a folha.' : e.message)}</div>`;
      return;
    }
    desenharRet();
  }

  // Linhas da folha: códigos em esmaltação agora / que iniciaram hoje, os que já têm apontamento
  // hoje e os adicionados à mão. Cada linha soma os defeitos (26) e a esmaltação de hoje (27).
  function linhasPlanilhaRet() {
    const hoje = G.hojeSP();
    const m = new Map();
    const linha = (cod) => {
      const k = normPeca(cod);
      if (!k) return null;
      if (!m.has(k)) m.set(k, { codigo: cod, def: new Map(), rejeicao: 0, esmaltacao: 0, abatido: 0, saldo: 0 });
      return m.get(k);
    };
    R.lotes.forEach((c) => linha(c.codigo_peca));
    extrasRet().forEach((c) => linha(c));
    R.apont.forEach((a) => {
      const l = linha(a.codigo_peca);
      l.def.set(a.defeito_id, (l.def.get(a.defeito_id) || 0) + a.quantidade);
      l.rejeicao += a.quantidade;
      l.abatido += a.consumido || 0;
      l.saldo += a.quantidade - (a.consumido || 0);
    });
    R.lotes.filter((c) => c.esmaltacao_em && new Intl.DateTimeFormat('en-CA', { timeZone: G.TZ }).format(new Date(c.esmaltacao_em)) === hoje)
      .forEach((c) => { linha(c.codigo_peca).esmaltacao += c.quantidade || 0; });
    return [...m.values()].sort((a, b) => String(a.codigo).localeCompare(String(b.codigo), 'pt-BR', { numeric: true }));
  }

  // Tabela no formato do papel. interativa = casas tocáveis (tela); senão, para imprimir.
  function tabelaFoc(ls, interativa) {
    const n = (v) => (v ? G.fmtNum(v) : '');
    const vazias = Math.max(0, FOC044.linhasMinimas - ls.length);
    const casa = (l, d) => {
      if (!interativa) return `<td class="casa">${n(l.def.get(d.id))}</td>`;
      const v = l.def.get(d.id) || 0, rot = `${G.esc(l.codigo)} · ${G.esc(d.nome)}`;
      return R.editar
        ? `<td class="casa"><input class="foc-inp" inputmode="numeric" pattern="[0-9]*" maxlength="6" value="${v || ''}" data-orig="${v}" data-cod="${G.esc(l.codigo)}" data-def="${d.id}" aria-label="${rot}"></td>`
        : `<td class="casa"><button type="button" class="foc-casa ${v ? 'tem' : ''}" data-cod="${G.esc(l.codigo)}" data-def="${d.id}" aria-label="${rot}: ${v} — somar mais"><span class="foc-n">${n(v)}</span><span class="foc-mais" aria-hidden="true">+</span></button></td>`;
    };
    return `<table class="foc-tabela ${interativa ? 'interativa' : ''} ${interativa && R.editar ? 'editando' : ''}">
      <thead>
        <tr><th class="foc-logo-cel fixa">${G.LOGO_TREMPS}</th>${R.defeitos.map((d) => `<th class="foc-nome">${G.esc(d.nome)}</th>`).join('')}
          <th class="foc-nome">Total de Rejeição</th><th class="foc-nome">Total Esmaltação</th></tr>
        <tr class="foc-nums"><th class="fixa">Código</th>${R.defeitos.map((d) => `<th>${d.codigo}</th>`).join('')}<th>26</th><th>27</th></tr>
      </thead>
      <tbody>${ls.map((l) => `<tr class="${interativa && normPeca(l.codigo) === R.ultimaLinha ? 'atual' : ''}">
          <td class="foc-cod fixa">${G.esc(l.codigo)}</td>${R.defeitos.map((d) => casa(l, d)).join('')}
          <td class="foc-tot">${n(l.rejeicao)}</td><td class="foc-tot">${n(l.esmaltacao)}</td></tr>`).join('')}
        ${Array.from({ length: vazias }, () => `<tr class="vazia"><td class="foc-cod fixa">&nbsp;</td>${R.defeitos.map(() => '<td class="casa"></td>').join('')}<td class="foc-tot"></td><td class="foc-tot"></td></tr>`).join('')}
      </tbody>
    </table>`;
  }

  function desenharRet(forcar) {
    const box = G.$('[data-ret-apontar]', app);
    if (!box) return;
    const ls = linhasPlanilhaRet();
    const alvo = G.$('[data-ret-tab]', box);
    const digitando = document.activeElement && document.activeElement.classList.contains('foc-inp') && alvo.contains(document.activeElement);
    const html = R.defeitos.length ? tabelaFoc(ls, true) : '<div class="vazio">Nenhum defeito cadastrado. Peça ao Admin (Cadastros › Defeitos).</div>';
    if ((forcar || !digitando) && alvo._html !== html) { const x = alvo.scrollLeft; alvo.innerHTML = html; alvo._html = html; alvo.scrollLeft = x; }
    G.$('[data-ret-dica]', box).textContent = 'Clique no + da casa (código × defeito) e diga quantas peças a mais. O número fica salvo na casa e vai somando. Errou? No painel do +, "Corrigir o total".';
    const ab = ls.reduce((t, l) => t + l.abatido, 0), sal = ls.reduce((t, l) => t + l.saldo, 0);
    G.$('[data-ret-saldo]', box).textContent = ab || sal ? `Hoje: ${G.fmtNum(ab)} peça(s) já abatida(s) da falta de lotes · saldo ${G.fmtNum(sal)} ainda sem lote.` : '';
  }

  // Casa = número salvo + botão "+". O "+" abre o painel "quantas a mais?" e soma (pedido 08/12/2026:
  // o número não se apaga, vai somando). Para diminuir: "Corrigir números" (as casas viram campos).
  function ligarCasasRet(tab) {
    tab.addEventListener('click', (e) => {
      const b = e.target.closest('.foc-casa');
      if (!b) return;
      somarCasaRet(Number(b.dataset.def), b.dataset.cod);
    });
    // modo edição: digitar o total da casa
    tab.addEventListener('keydown', (e) => {
      const i = e.target.closest('.foc-inp');
      if (i && e.key === 'Enter') { e.preventDefault(); i.blur(); }
    });
    tab.addEventListener('focusin', (e) => { const i = e.target.closest('.foc-inp'); if (i) i.select(); });
    tab.addEventListener('change', (e) => {
      const i = e.target.closest('.foc-inp');
      if (!i) return;
      const txt = i.value.trim();
      if (txt !== '' && !/^[0-9]+$/.test(txt)) { G.toast('Digite só números.', 'erro'); i.value = Number(i.dataset.orig) || ''; return; }
      const novo = txt === '' ? 0 : Number(txt);
      if (novo === Number(i.dataset.orig)) return;
      ajustarRet(Number(i.dataset.def), i.dataset.cod, novo, i);
    });
  }

  const totalCasaRet = (defId, cod) => R.apont.filter((a) => a.defeito_id === defId && normPeca(a.codigo_peca) === normPeca(cod)).reduce((t, a) => t + a.quantidade, 0);

  // Painel do "+": quantas peças a mais nesta casa
  function somarCasaRet(defId, cod) {
    const d = R.defeitos.find((x) => x.id === defId);
    if (!d || !cod) return;
    const atual = totalCasaRet(defId, cod);
    const m = G.modal({
      titulo: `${d.nome} · ${cod}`,
      corpo: `<div class="foc-somar">
          <p class="muted" style="margin:0">Já na casa hoje: <strong data-atual>${G.fmtNum(atual)}</strong></p>
          <label class="campo"><span>Quantas a mais?</span>
            <input class="input input-grande num" data-qtd-mais inputmode="numeric" pattern="[0-9]*" maxlength="6" placeholder="Ex.: 15" autocomplete="off"></label>
          <div class="foc-chips">${[1, 5, 10, 50].map((n) => `<button type="button" class="btn" data-chip="${n}">+${n}</button>`).join('')}</div>
          <p class="muted pequeno" data-previa style="margin:0"></p>
          <button type="button" class="btn-link pequeno" data-corrigir>Errou? Corrigir o total desta casa (diminuir)</button>
        </div>`,
      botoes: [
        { texto: 'Cancelar' },
        { texto: 'Adicionar', classe: 'btn-primario', acao: async (mm) => {
          const v = G.$('[data-qtd-mais]', mm.el).value.trim();
          if (!/^[0-9]+$/.test(v) || Number(v) < 1) throw new Error('Digite quantas peças a mais (1 ou mais).');
          await apontarRet(defId, Number(v), cod);   // sem btn: se der erro, o painel mostra e continua aberto
          G.toast(`+${G.fmtNum(Number(v))} ${d.nome} (${cod}) — agora ${G.fmtNum(totalCasaRet(defId, cod))}.`, 'ok');
        } },
      ],
    });
    const inp = document.querySelector('[data-qtd-mais]');
    const corpo = inp.closest('.foc-somar');
    const previa = G.$('[data-previa]', corpo);
    const mostrar = () => {
      const q = Number(inp.value) || 0;
      previa.textContent = q > 0 ? `Vai ficar ${G.fmtNum(atual + q)} na casa (${G.fmtNum(atual)} + ${G.fmtNum(q)}).` : '';
    };
    inp.addEventListener('input', mostrar);
    inp.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') { e.preventDefault(); const ok = [...m.el.querySelectorAll('.modal-rodape .btn')].pop(); if (ok) ok.click(); }
    });
    corpo.addEventListener('click', (e) => {
      const c = e.target.closest('[data-chip]');
      if (c) { inp.value = String((Number(inp.value) || 0) + Number(c.dataset.chip)); mostrar(); inp.focus(); return; }
      if (e.target.closest('[data-corrigir]')) { m.fechar(); editarCasaRet(defId, cod); }
    });
    setTimeout(() => inp.focus(), 100);
  }

  // Corrigir o total de hoje daquela casa (subir ou baixar)
  function editarCasaRet(defId, cod) {
    const d = R.defeitos.find((x) => x.id === defId);
    if (!d || !cod) return;
    const atual = totalCasaRet(defId, cod);
    const m = G.modal({
      titulo: `Corrigir · ${d.nome} · ${cod}`,
      corpo: `<p class="muted" style="margin-bottom:8px">Código <strong>${G.esc(cod)}</strong>. Hoje estão apontadas <strong>${G.fmtNum(atual)}</strong>. Qual o total certo?</p>
        <div class="foc-stepper"><button class="btn" type="button" data-passo="-1" aria-label="Menos 1">−</button>
          <input class="input input-grande num" data-qtd-ret inputmode="numeric" pattern="[0-9]*" value="${atual}">
          <button class="btn" type="button" data-passo="1" aria-label="Mais 1">+</button></div>`,
      botoes: [
        { texto: 'Cancelar' },
        { texto: 'Salvar', classe: 'btn-primario', acao: async (mm) => {
          const v = G.$('[data-qtd-ret]', mm.el).value.trim();
          if (!/^[0-9]+$/.test(v)) throw new Error('Digite um número inteiro (0 ou mais).');
          if (Number(v) !== atual) await ajustarRet(defId, cod, Number(v));
        } },
      ],
    });
    const inp = document.querySelector('[data-qtd-ret]');
    const caixa = inp && inp.closest('.foc-stepper');
    if (caixa) caixa.addEventListener('click', (e) => {
      const p = e.target.closest('[data-passo]');
      if (p) inp.value = Math.max(0, (Number(inp.value) || 0) + Number(p.dataset.passo));
    });
    setTimeout(() => { if (inp) { inp.focus(); inp.select(); } }, 100);
    return m;
  }

  async function ajustarRet(defId, cod, total, inp) {
    const d = R.defeitos.find((x) => x.id === defId);
    if (!d) return;
    if (inp) inp.classList.add('enviando');
    try {
      const r = await G.rpc('gaiola_retrabalho_ajustar', { p_token: G.token(), p_codigo_peca: cod, p_defeito_id: defId, p_total: total });
      G.vibrar(25);
      R.ultimaLinha = normPeca(cod);
      G.toast(`${d.nome} (${cod}): ${G.fmtNum(r.antes)} → ${G.fmtNum(r.total)}.`, 'ok');
      if (r.abatido) G.toast(`${G.fmtNum(r.abatido)} peça(s) abatida(s) da falta de um lote.`, 'ok', 4000);
      if (inp) inp.dataset.orig = String(r.total);
      await carregarRet();
    } catch (e) {
      G.vibrar([80, 60, 80]);
      G.toast(e.message === G.SEM_REDE ? 'Sem conexão — nada foi registrado' : e.message, 'erro', 6000);
      if (inp) inp.value = Number(inp.dataset.orig) || '';
      if (!inp) throw e;
    } finally {
      if (inp) inp.classList.remove('enviando');
    }
  }

  async function apontarRet(defId, qtd, cod, btn) {
    const d = R.defeitos.find((x) => x.id === defId);
    if (!d || !cod) return;
    if (btn) btn.classList.add('enviando');
    try {
      const r = await G.rpc('gaiola_retrabalho_apontar', { p_token: G.token(), p_codigo_peca: cod, p_defeito_id: d.id, p_quantidade: qtd });
      G.vibrar(25);
      R.apont.push({ id: r.id, codigo_peca: r.codigo_peca, defeito_id: d.id, quantidade: qtd, consumido: 0, criado_em: new Date().toISOString() });
      R.ultimaLinha = normPeca(r.codigo_peca);
      desenharRet();
      if (r.abatido) { G.toast(`${G.fmtNum(r.abatido)} peça(s) abatida(s) da falta de um lote.`, 'ok', 4000); agendarRet(); }
    } catch (e) {
      // sem fila escondida: se não gravou, o toque não conta
      G.vibrar([80, 60, 80]);
      G.toast(e.message === G.SEM_REDE ? 'Sem conexão — nada foi registrado' : e.message, 'erro', 5000);
      if (!btn) throw e;
    } finally {
      if (btn) btn.classList.remove('enviando');
    }
  }


  // PDF no layout do papel FOC044 (A4 deitado). Configuração em FOC044, no topo do arquivo.
  function imprimirFoc044() {
    const ls = linhasPlanilhaRet().filter((l) => l.rejeicao || l.esmaltacao);
    G.$$('#foc-print').forEach((x) => x.parentNode.removeChild(x));
    const el = G.el(`<div id="foc-print">
      <div class="foc-print-tit">${G.esc(FOC044.titulo)}</div>
      ${tabelaFoc(ls, false)}
      <div class="foc-print-pe"><div class="foc-print-data">Data: <span>${G.fmtData(G.hojeSP())}</span></div>
        <div class="foc-print-rod">${G.esc(FOC044.rodape)}</div></div>
    </div>`);
    document.body.appendChild(el);
    document.body.classList.add('imprimindo-foc');
    const t = document.title;
    document.title = `FOC044 ${G.fmtData(G.hojeSP()).replace(/\//g, '-')}`;
    const fim = () => { document.body.classList.remove('imprimindo-foc'); document.title = t; window.removeEventListener('afterprint', fim); };
    window.addEventListener('afterprint', fim);
    window.print();
    setTimeout(fim, 1500);
  }

  // =================================================================
  // ALARMES ENTRE SETORES
  //   Recusa -> Produção · Falta -> Esmaltação. Toca até alguém tocar em "Recebido".
  // =================================================================
  const A = { ligado: false, aberto: null, el: null, timer: null, lista: [] };

  function iniciarAlarmes() {
    if (A.ligado) return;
    A.ligado = true;
    G.sb.channel('gaiolas-alarmes')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'gaiola_alarmes' }, () => {
        verificarAlarmes();
        if (C.tela === 'inicio') { const d = G.dispositivo(); if (d) carregarEnviados(d.setor); }
      })
      .subscribe();
    setInterval(verificarAlarmes, 30000);
    document.addEventListener('visibilitychange', () => { if (!document.hidden) verificarAlarmes(); });
    // tocar na notificação com o app já aberto
    if (navigator.serviceWorker) {
      navigator.serviceWorker.addEventListener('message', (e) => {
        if (e.data && e.data.tipo === 'abrir-alarme') {
          const u = new URL(e.data.url);
          history.pushState(null, '', u.search || location.pathname);
          rota();
        }
      });
    }
    verificarAlarmes();
  }

  async function verificarAlarmes() {
    if (!C.eu || !G.token()) return;
    let lista;
    try { lista = await G.rpc('gaiola_alarmes_pendentes', { p_token: G.token() }); } catch (_) { return; }
    A.lista = lista || [];
    if (A.aberto && !A.lista.some((x) => x.id === A.aberto.id)) fecharAlarme(); // alguém já viu ou foi resolvido
    if (!A.aberto && A.lista.length) abrirAlarme(A.lista[0]);
  }

  function abrirAlarme(al) {
    A.aberto = al;
    const extra = A.lista.length > 1 ? ` · mais ${A.lista.length - 1} esperando` : '';
    const el = G.el(`<div class="alarme-tela" role="alertdialog" aria-modal="true" aria-labelledby="alarme-titulo">
      <div class="alarme-caixa">
        <div class="alarme-sino" aria-hidden="true">!</div>
        <div class="alarme-tipo">${al.tipo === 'recusa' ? 'Recusa da Esmaltação' : 'Falta para justificar'}</div>
        ${(() => {
          // A mensagem começa com "PEÇA · CLIENTE" (gatilho do banco): a peça vira o título e o lote fica pequeno.
          const [l1, ...resto] = String(al.mensagem || '').split('\n');
          const [peca, ...cli] = l1.split(' · ');
          const temPeca = resto.length && cli.length;
          return temPeca
            ? `<h1 id="alarme-titulo">${G.esc(peca)}</h1><div class="alarme-sub">${G.esc(cli.join(' · '))}</div>
               <div class="alarme-lote">${G.esc(al.gaiola ? `${al.gaiola}${al.lote ? ' · lote ' + String(al.lote).split('/')[1] : ''}` : al.lote || '')}</div>
               <p class="alarme-msg">${G.esc(resto.join('\n'))}</p>`
            : `<h1 id="alarme-titulo">${G.esc(al.gaiola || al.lote)}</h1><p class="alarme-msg">${G.esc(al.mensagem)}</p>`;
        })()}
        <p class="alarme-quando">${G.esc(G.haQuanto(al.criado_em))}${al.criado_por ? ' · ' + G.esc(al.criado_por) : ''}${extra}</p>
        <button class="btn btn-grande alarme-abrir" data-abrir>Recebido — ver o que está errado</button>
        <button class="btn btn-grande alarme-vi" data-vi>Recebido</button>
      </div>
    </div>`);
    document.body.appendChild(el);
    A.el = el;
    const tocar = () => { G.vibrar([400, 150, 400, 150, 400]); G.bipe('erro'); };
    tocar();
    clearInterval(A.timer);
    A.timer = setInterval(tocar, 4000);
    const marcar = async (abrir) => {
      G.$$('button', el).forEach((b) => (b.disabled = true));
      try {
        await G.rpc('gaiola_alarme_visto', { p_token: G.token(), p_id: al.id });
      } catch (e) {
        G.toast(e.message, 'erro', 5000);
        G.$$('button', el).forEach((b) => (b.disabled = false));
        return;
      }
      fecharAlarme();
      G.toast('Registrado: alarme recebido.', 'ok');
      if (abrir) irPara('ciclo=' + encodeURIComponent(al.ciclo_id));
      else setTimeout(verificarAlarmes, 300);
    };
    G.$('[data-vi]', el).addEventListener('click', () => marcar(false));
    G.$('[data-abrir]', el).addEventListener('click', () => marcar(true));
  }

  function fecharAlarme() {
    clearInterval(A.timer);
    A.timer = null;
    if (A.el) A.el.remove();
    A.el = null;
    A.aberto = null;
  }

  // Cartão "Ativar alarmes" (notificação mesmo com o celular bloqueado)
  const b64urlParaBytes = (s) => {
    const b = atob((s + '='.repeat((4 - (s.length % 4)) % 4)).replace(/-/g, '+').replace(/_/g, '/'));
    return Uint8Array.from(b, (ch) => ch.charCodeAt(0));
  };
  async function inscreverPush() {
    const reg = await navigator.serviceWorker.ready;
    let sub = await reg.pushManager.getSubscription();
    if (!sub) {
      const chave = await G.rpc('gaiola_push_chave_publica');
      if (!chave) throw new Error('os alarmes ainda não foram configurados no servidor.');
      sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64urlParaBytes(chave) });
    }
    const j = sub.toJSON();
    await G.rpc('gaiola_push_inscrever', { p_token: G.token(), p_endpoint: j.endpoint, p_p256dh: j.keys.p256dh, p_auth: j.keys.auth });
  }
  // Teste: o servidor espera 15 s (tempo de bloquear a tela) e manda uma notificação só para
  // este celular. Não cria alarme nem aparece no histórico. Edge gaiolas-push { teste: true }.
  function ligarTesteAlarme(box) {
    const bt = G.$('[data-testar]', box), msg = G.$('[data-teste-msg]', box);
    bt.addEventListener('click', async () => {
      bt.disabled = true;
      msg.classList.remove('oculto');
      let s = 15;
      msg.innerHTML = `<strong>Bloqueie a tela agora.</strong> A notificação de teste chega em <b data-seg>${s}</b> s.`;
      const tm = setInterval(() => { s = Math.max(0, s - 1); const b = G.$('[data-seg]', msg); if (b) b.textContent = s; }, 1000);
      try {
        const r = await G.funcao('gaiolas-push', { teste: true, token: G.token(), atraso: 15 });
        clearInterval(tm);
        if (r && r.ok) {
          msg.innerHTML = `<strong>Teste enviado.</strong> Se a notificação <u>não</u> chegou com a tela bloqueada:
            <ul><li>Configurações › Apps › Chrome › Bateria › <b>Sem restrições</b></li>
            <li>"Não perturbe" desligado (ou o Chrome como exceção)</li>
            <li>Volume de notificação ligado</li>
            <li>iPhone: o app precisa estar instalado na Tela de Início e aberto pelo ícone</li></ul>`;
        } else {
          msg.innerHTML = `<span style="color:var(--vermelho)">${G.esc((r && r.error) || 'O servidor não conseguiu enviar o teste.')}</span>`;
        }
      } catch (e) {
        clearInterval(tm);
        msg.innerHTML = `<span style="color:var(--vermelho)">Não consegui pedir o teste: ${G.esc(e.message)}</span>`;
      } finally { bt.disabled = false; }
    });
  }

  async function cardAlarmes(box, setor) {
    // Desde 05/12/2026 só a Produção recebe alarme (recusa da Esmaltação). Falta vai para o
    // Retrabalho, sem alarme; Esmaltação, Expedição e Retrabalho não têm o cartão.
    if (!box || setor !== 'producao') return;
    const oQue = 'a Esmaltação recusar uma gaiola';
    const suporta = 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window && window.isSecureContext;
    const ios = /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
    const instalado = navigator.standalone === true || window.matchMedia('(display-mode: standalone)').matches;
    // iPhone no Safari: a Apple só entrega alarme com a tela bloqueada para o app INSTALADO na Tela de Início.
    if (ios && !instalado) {
      box.innerHTML = `<div class="card pilha alarme-ativar alarme-ios">
        <strong>iPhone: para o alarme tocar com a tela bloqueada, instale o app</strong>
        <ol>
          <li>Toque em <b>Compartilhar</b> <span aria-hidden="true">(quadrado com a seta, na barra do Safari)</span>.</li>
          <li>Toque em <b>Adicionar à Tela de Início</b> e depois em <b>Adicionar</b>.</li>
          <li>Abra pelo <b>ícone verde da Tremps</b> e pareie de novo: embaixo do login, <b>Parear este aparelho</b> e digite o código do Admin.</li>
          <li>Dentro do app, toque em <b>Ativar alarmes</b> e em <b>Permitir</b>.</li>
        </ol>
        <p class="muted pequeno">O app instalado não enxerga o pareamento feito aqui no Safari, por isso precisa parear lá. Depois, exclua este pareamento antigo em Admin › Celulares. Precisa do iOS 16.4 ou mais novo. Enquanto isso, com esta tela aberta, o alarme toca na tela.</p>
      </div>`;
      return;
    }
    if (!suporta) {
      box.innerHTML = `<div class="aviso atencao" style="margin-bottom:12px"><strong>Este aparelho não recebe alarmes com a tela bloqueada.</strong> ${ios
        ? 'Atualize o iPhone para o iOS 16.4 ou mais novo (Ajustes › Geral › Atualização de Software).'
        : 'Use o Chrome no Android.'} Com o app aberto, o alarme toca na tela.</div>`;
      return;
    }
    if (Notification.permission === 'denied') {
      box.innerHTML = `<div class="aviso erro" style="margin-bottom:12px"><strong>Alarmes bloqueados neste celular.</strong> No Chrome: cadeado ao lado do endereço → Permissões → Notificações → Permitir. Depois, abra esta tela de novo.</div>`;
      return;
    }
    if (Notification.permission === 'granted') {
      try {
        await inscreverPush();
        box.innerHTML = `<div class="alarme-ok"><i></i><span>Alarmes ligados: este celular toca quando ${oQue}.</span>
          <button class="btn btn-pequeno alarme-testar" type="button" data-testar>Testar alarme</button></div>
          <div class="alarme-teste oculto" data-teste-msg role="status"></div>`;
        ligarTesteAlarme(box);
      } catch (e) {
        box.innerHTML = `<div class="aviso erro" style="margin-bottom:12px">Não consegui ligar os alarmes: ${G.esc(e.message)}</div>`;
      }
      return;
    }
    box.innerHTML = `<div class="card pilha alarme-ativar">
      <strong>Ative os alarmes deste celular</strong>
      <p class="muted pequeno">Ele vai tocar e vibrar quando ${oQue}, mesmo com a tela bloqueada. Depois de ativar, toque em "Permitir".</p>
      <button class="btn btn-primario btn-bloco" data-ativar>Ativar alarmes</button>
    </div>`;
    G.$('[data-ativar]', box).addEventListener('click', async () => {
      try { await Notification.requestPermission(); } catch (_) {}
      cardAlarmes(box, setor);
    });
  }

  // Quem mandou vê se chegou: avisos do setor hoje, com "recebido por"
  async function carregarEnviados(setor) {
    const box = G.$('[data-enviados-box]', app);
    if (!box) return;
    let ls;
    try {
      ls = await G.q(G.sb.from('gaiola_alarmes').select('id, tipo, titulo, setor_destino, criado_em, criado_por, visto_em, visto_por, toques, encerrado_em, encerrado_motivo, ciclo_id, gaiola_ciclos(codigo, gaiola, numero, origem, cliente, codigo_peca, data_apontamento)')
        .eq('origem_setor', setor).gte('criado_em', G.inicioDia(G.hojeSP())).order('criado_em', { ascending: false }).limit(8));
    } catch (_) { return; }
    if (C.tela !== 'inicio') return;
    box.classList.toggle('oculto', !ls.length);
    const tipoAl = { recusa: 'Recusa', falta: 'Falta' };
    const html = ls.map((a) => `<button class="item-pend" data-ciclo="${a.ciclo_id}" style="--cor:${a.visto_em ? 'var(--expedicao)' : a.encerrado_em ? 'var(--jateamento)' : 'var(--vermelho)'}">
      <div style="min-width:0">${a.gaiola_ciclos ? G.cabecalhoLote(a.gaiola_ciclos, { tamanho: 'medio' }) : `<div class="ip-cod" style="font-size:.95rem">${G.esc(a.titulo)}</div>`}
        <div class="ip-sub">${a.gaiola_ciclos ? `<strong>${G.esc(tipoAl[a.tipo] || 'Aviso')}</strong> · ` : ''}${statusAlarme(a)}</div></div>
      <div class="ip-dir"><span>${G.fmtHora(a.criado_em)}</span></div>
    </button>`).join('');
    const alvo = G.$('[data-enviados]', box);
    if (alvo._html !== html) { alvo.innerHTML = html; alvo._html = html; }
  }
  function statusAlarme(a) {
    const para = a.setor_destino === 'producao' ? 'Produção' : a.setor_destino === 'esmaltacao' ? 'Esmaltação' : 'Expedição';
    if (a.visto_em) return `✓ Recebido por <strong>${G.esc(a.visto_por || '—')}</strong> às ${G.fmtHora(a.visto_em)} (${para})`;
    if (a.encerrado_em) return `${G.esc(a.encerrado_motivo || 'Encerrado')} (${para})`;
    return `<span style="color:var(--vermelho);font-weight:700">A ${para} ainda não recebeu</span> · tocou ${a.toques} vez${a.toques > 1 ? 'es' : ''}`;
  }

  // Tocar num lote da lista abre o lote (um só ouvinte para a página toda)
  app.addEventListener('click', (e) => {
    if (C.tela !== 'inicio') return;
    const b = e.target.closest('[data-ciclo]');
    if (b) irPara('ciclo=' + encodeURIComponent(b.dataset.ciclo));
  });

  // Atualiza só o que mudou (sem piscar e sem pular o scroll)
  function remendar(box, itens, desenhar) {
    const atuais = new Map(Array.from(box.children).map((el) => [el.dataset.k, el]));
    let anterior = null;
    itens.forEach((it) => {
      const html = desenhar(it);
      let el = atuais.get(it.id);
      if (!el || el._html !== html) {
        const novo = G.el(html);
        novo.dataset.k = it.id;
        novo._html = html;
        if (el) el.replaceWith(novo);
        el = novo;
      }
      atuais.delete(it.id);
      const ref = anterior ? anterior.nextSibling : box.firstChild;
      if (ref !== el) box.insertBefore(el, ref);
      anterior = el;
    });
    atuais.forEach((el) => el.remove());
  }

  function htmlItem(it) {
    const vermelho = VERMELHOS.includes(it.status);
    let alerta = '';
    if (it.status === 'correcao_producao') alerta = 'Recusada pela Esmaltação — corrigir';
    return `<button class="item-pend ${vermelho ? 'vermelho' : ''}" data-ciclo="${it.id}">
      <div style="min-width:0">
        ${G.cabecalhoLote(it, { tamanho: 'medio' })}
        ${alerta ? `<div class="ip-alerta">${G.esc(alerta)}</div>` : ''}
      </div>
      <div class="ip-dir"><span class="ip-qtd">${G.fmtNum(it.quantidade)} pç</span>${G.seloStatus(it.status)}<span>${G.haQuanto(it.desde)}</span></div>
    </button>`;
  }

  // Fila do Retrabalho: um lote com falta por linha. Espera contada desde a Expedição;
  // passou de justificativa_pendente_horas (parâmetro do Admin) fica vermelho. Sem som.
  function htmlItemRetrabalho(it) {
    const horas = Number((C.ultimaPend && C.ultimaPend.pendente_horas) || 4);
    const atrasado = it.expedicao_em && Date.now() - new Date(it.expedicao_em).getTime() > horas * 3600000;
    return `<button class="item-pend ret-item ${atrasado ? 'vermelho' : ''}" data-ciclo="${it.id}">
      <div style="min-width:0">
        ${G.cabecalhoLote(it, { tamanho: 'medio' })}
        <div class="ret-nums">Faltaram <b>${G.fmtNum(it.falta)}</b>${it.falta_auto ? ` · <b>${G.fmtNum(it.falta_auto)}</b> do retrabalho` : ''}
          <span class="ret-falta">faltam ${G.fmtNum(it.falta_pendente)}</span></div>
      </div>
      <div class="ip-dir"><span class="ret-espera ${atrasado ? 'atrasado' : ''}">${atrasado ? 'Atrasado · ' : 'Espera '}${G.esc(G.haQuanto(it.expedicao_em || it.desde))}</span></div>
    </button>`;
  }

  async function carregarPendencias() {
    if (C.tela !== 'inicio') return;
    const erroBox = G.$('[data-erro-pend]', app);
    let r;
    try {
      r = await G.rpc('gaiola_pendencias', ehAdmDisp() ? { p_token: G.token(), p_setor: admSetor() } : { p_token: G.token() });
    } catch (e) {
      if (C.tela !== 'inicio') return;
      erroBox.textContent = e.message === G.SEM_REDE ? 'Sem conexão — a lista pode estar desatualizada.' : e.message;
      erroBox.classList.remove('oculto');
      return;
    }
    if (C.tela !== 'inicio') return;
    erroBox.classList.add('oculto');
    // Dia e número do lote para o cabeçalho (a pendência não traz): leitura simples, sem mudar o banco.
    // Se falhar, a lista sai sem o dia.
    const ids = (r.itens || []).map((i) => i.id);
    if (ids.length) {
      try {
        const extra = await G.q(G.sb.from('gaiola_ciclos').select('id, data_apontamento, numero, aberto_em').in('id', ids));
        const m = new Map(extra.map((x) => [x.id, x]));
        r.itens.forEach((i) => Object.assign(i, m.get(i.id) || {}));
      } catch (_) {}
      if (C.tela !== 'inicio') return;
    }
    C.ultimaPend = r;
    desenharPendencias();
  }

  function desenharPendencias() {
    const r = C.ultimaPend;
    if (!r || C.tela !== 'inicio') return;
    const itens = r.itens || [];
    const ret = r.setor === 'retrabalho';   // fila própria: sem "Atenção", sem som, sem vibração
    const vermelhos = ret ? [] : itens.filter((i) => VERMELHOS.includes(i.status));
    const normais = ret ? itens : itens.filter((i) => !VERMELHOS.includes(i.status));

    // Alerta (vibração + som) quando aparece uma pendência vermelha nova
    const ids = new Set(vermelhos.map((i) => i.id));
    if (C.conhecidos) {
      const novos = vermelhos.filter((i) => !C.conhecidos.has(i.id));
      if (novos.length) {
        G.vibrar([300, 120, 300, 120, 300]);
        G.bipe('erro');
        G.toast(`Nova pendência: ${novos[0].codigo_peca} · ${novos[0].cliente} — ${G.statusInfo(novos[0].status).nome}`, 'erro', 6000);
      }
    }
    C.conhecidos = ids;

    const alertas = G.$('[data-alertas]', app);
    if (vermelhos.length) {
      if (!G.$('[data-lista-verm]', alertas)) alertas.innerHTML = `<div class="titulo-secao" style="color:var(--vermelho)"><span>Atenção — resolver primeiro</span><span data-total-verm></span></div><div data-lista-verm></div><div style="height:14px"></div>`;
      G.$('[data-total-verm]', alertas).textContent = vermelhos.length;
      remendar(G.$('[data-lista-verm]', alertas), vermelhos, htmlItem);
    } else alertas.innerHTML = '';

    remendar(G.$('[data-lista]', app), normais, ret ? htmlItemRetrabalho : htmlItem);
    const nf = G.$('[data-ret-nfaltas]', app);
    if (nf) nf.textContent = normais.length ? String(normais.length) : '';
    G.$('[data-vazio]', app).classList.toggle('oculto', normais.length > 0);
    G.$('[data-total]', app).textContent = normais.length ? String(normais.length) : '';

    const filaBox = G.$('[data-fila-box]', app);
    if (filaBox) {
      const fila = r.programacao || [];
      filaBox.classList.toggle('oculto', !fila.length);
      const html = fila.map((f) => {
        const pct = f.programado ? Math.min(100, Math.round((f.realizado / f.programado) * 100)) : 0;
        return `<div class="linha-fila">
          <div class="ordem">${f.ordem}</div>
          <div><strong>${G.esc(f.codigo_peca)}</strong> <span class="muted">· ${G.esc(f.cliente)}</span>${f.obs ? `<div class="muted pequeno">${G.esc(f.obs)}</div>` : ''}</div>
          <div class="num" style="font-weight:700">${G.fmtNum(f.realizado)} / ${G.fmtNum(f.programado)}</div>
          <div class="barra-prog"><i class="${pct >= 100 ? 'cheia' : ''}" style="width:${pct}%"></i></div>
        </div>`;
      }).join('');
      const fb = G.$('[data-fila]', app);
      if (fb._html !== html) { fb.innerHTML = html; fb._html = html; }
    }
  }

  function ligarRealtime() {
    const agendar = () => {
      clearTimeout(C.timerRT);
      C.timerRT = setTimeout(() => { carregarPendencias(); if (C.aoMudar) C.aoMudar(); }, 400);
    };
    if (!C.canal) {
      C.canal = G.sb.channel('gaiolas-celular')
        .on('postgres_changes', { event: '*', schema: 'public', table: 'gaiola_ciclos' }, agendar)
        .on('postgres_changes', { event: '*', schema: 'public', table: 'gaiola_programacao' }, agendar)
        .subscribe();
      document.addEventListener('visibilitychange', () => { if (!document.hidden) agendar(); });
    }
    // Segurança caso o Realtime caia: confere a cada minuto. E atualiza o "há X min".
    clearInterval(C.timerPoll);
    clearInterval(C.timerTick);
    C.timerPoll = setInterval(() => { if (!document.hidden) { carregarPendencias(); if (C.aoMudar) C.aoMudar(); } }, 60000);
    C.timerTick = setInterval(desenharPendencias, 30000);
  }

  // =================================================================
  // Gaiola / lote: decide entre AÇÃO (celular do setor da vez) e VISUALIZAÇÃO
  // =================================================================
  async function telaLote({ gaiola, ciclo }, eu) {
    const cod = gaiola ? G.codigoGaiola(gaiola) : null;
    const voltar = [{ texto: 'Ler outra gaiola', classe: 'btn-primario', acao: abrirLeitor }, { texto: 'Início', acao: () => irPara('') }];
    if (gaiola && !cod) return telaMensagem({ titulo: 'Código inválido', texto: `"${gaiola}" não é um código de gaiola.`, botoes: voltar });
    if (!cod && !/^[0-9a-f-]{36}$/i.test(ciclo || '')) return telaMensagem({ titulo: 'Lote inválido', texto: 'Link de lote inválido.', botoes: voltar });
    const alvo = cod ? { p_gaiola: cod } : { p_ciclo: ciclo };
    const leituraAntes = C.leitura;

    if (eu && G.token()) {
      let ler;
      try {
        ler = await G.rpc('gaiola_ler', { p_token: G.token(), ...alvo });
      } catch (e) {
        if (/não está pareado/i.test(e.message)) { G.esquecerPareamento(); aplicarSetor(); desenharCab(eu); }
        return telaVer(alvo, eu, e.message);
      }
      // Lida na mão (NFC ou QR da etiqueta) nos últimos 2 min? Tocar na lista ou digitar não conta.
      const l = C.leitura;
      const lidaNaMao = !!(cod && l && l.codigo === cod && ['nfc', 'qr', 'link'].includes(l.via) && Date.now() - l.em < 120000);
      const problemaTag = cod ? await conferirTag(cod) : null;
      if (problemaTag) { G.vibrar([300, 100, 300]); G.bipe('erro'); return telaVer(alvo, eu, problemaTag); }
      if (ler.pode_agir && ehAdmDisp() && SETORES_ADM.includes(ler.setor_da_vez)) {
        sessionStorage.setItem('gaiola_adm_setor', ler.setor_da_vez);   // a cor e a volta seguem a etapa do lote
        aplicarSetor();
      }
      if (ler.pode_agir) return telaAcao(ler, eu, lidaNaMao);
      await telaVer(alvo, eu, null, ler);
      vigiarTela(() => { C.leitura = leituraAntes; return telaLote({ gaiola, ciclo }, eu); });
      return;
    }
    await telaVer(alvo, eu);
    vigiarTela(() => telaLote({ gaiola, ciclo }, eu));
  }

  // Tela só de ver (gaiola em outro setor, ou aguardando): quando o lote muda no banco,
  // redesenha sozinha. Se agora for a vez deste celular, já vira a tela da etapa.
  // Formulário aberto NÃO é redesenhado (apagaria o que a pessoa digitou).
  function vigiarTela(redesenhar) {
    const marca = (C.marcaTela = (C.marcaTela || 0) + 1);
    C.tela = 'ver';
    C.aoMudar = async () => {
      if (C.tela !== 'ver' || C.marcaTela !== marca || G.$('.modal-fundo')) return;
      const y = window.scrollY;
      C.aoMudar = null;
      await redesenhar();
      if (C.tela === 'ver') window.scrollTo(0, y);
    };
  }

  // ---------------- Visualização (sem botões de ação) ----------------
  function passos(c) {
    if (!c) return '';
    const externa = c.origem === 'externa';
    // Retrabalho só entra na barra quando o lote teve falta
    const temRet = c.status === 'pendente_justificativa' || (c.falta || 0) > 0 || (c.falta_justificada || 0) > 0;
    const lista = (externa ? ['esmaltacao', 'expedicao'] : ['producao'].concat(c.destino === 'jatear' ? ['jateamento'] : [], ['esmaltacao', 'expedicao']))
      .concat(temRet ? ['retrabalho'] : [], ['fim']);
    const nomes = { producao: 'Produção', jateamento: 'Jateamento', esmaltacao: 'Esmaltação', expedicao: 'Expedição', retrabalho: 'Retrabalho', fim: 'Fim' };
    const cores = { producao: 'var(--producao)', jateamento: 'var(--jateamento)', esmaltacao: 'var(--esmaltacao)', expedicao: 'var(--expedicao)', retrabalho: 'var(--retrabalho)', fim: 'var(--expedicao)' };
    const atualPor = {
      aguardando_jateamento: 'jateamento', correcao_producao: 'producao', disponivel_esmaltacao: 'esmaltacao',
      em_esmaltacao: 'esmaltacao', aguardando_embalagem: 'expedicao', correcao_quantidade: 'fim', pendente_justificativa: 'retrabalho',
    };
    const vermelho = VERMELHOS.includes(c.status);
    let idx = c.status === 'encerrada' ? lista.length : lista.indexOf(atualPor[c.status]);
    if (c.status === 'cancelada') idx = -1;
    return `<div class="progresso">${lista.map((s, i) => {
      const cls = i < idx ? 'feito' : i === idx ? 'atual' : '';
      const cor = vermelho && i === idx ? 'var(--vermelho)' : cores[s];
      return `<div class="passo ${cls}" style="--cor:${cor}"><i></i>${nomes[s]}</div>`;
    }).join('')}</div>`;
  }

  function ultimoMovimento(c) {
    const ev = (c.eventos || []).map((e) => e.em);
    return ev.length ? ev[ev.length - 1] : c.aberto_em;
  }

  const linhaTempo = (c) => G.linhaTempoHTML(c.eventos);

  function dadosCiclo(c) {
    const linhas = [
      ['Lote', c.codigo + (c.origem === 'externa' ? ' (externa)' : '')],
      ['Cliente', c.cliente],
      ['Cód. / Peça', c.codigo_peca],
      ['Quantidade', G.fmtNum(c.quantidade) + (c.quantidade !== c.quantidade_original ? ` (era ${G.fmtNum(c.quantidade_original)})` : '')],
    ];
    if (c.origem === 'interna') {
      linhas.push(['Destino', c.destino === 'jatear' ? 'Jatear' : 'Liberar']);
      linhas.push(['Quem fez', c.quem_fez]);
      linhas.push(['Pré-inspeção', c.pre_inspecao_por]);
      linhas.push(['Apontado por', `${c.producao_por || '—'} · ${G.fmtDataHora(c.producao_em)}`]);
      if (c.jateamento_liberado_em) linhas.push(['Jateamento liberado', `${c.jateamento_liberado_por} · ${G.fmtDataHora(c.jateamento_liberado_em)}`]);
    }
    if (c.esmaltacao_em) linhas.push([c.origem === 'externa' ? 'Registrado por' : 'Esmaltação', `${c.esmaltacao_por} · ${G.fmtDataHora(c.esmaltacao_em)}`]);
    if (c.recebido_em) linhas.push(['Recebido', `${c.recebido_por} · ${G.fmtDataHora(c.recebido_em)}`]);
    if (c.expedicao_em) {
      linhas.push(['Expedição', `${c.expedicao_por} · ${G.fmtDataHora(c.expedicao_em)}`]);
      linhas.push(['Embalado', `${G.fmtNum(c.embalagens_qtd)} × ${G.fmtNum(c.embalagem_capacidade || 0)} = ${G.fmtNum(c.total_embalado)}`]);
      if (c.sobra_usada) linhas.push(['Sobra usada', G.fmtNum(c.sobra_usada)]);
      if (c.sobra_gerada) linhas.push(['Sobra (estoque)', G.fmtNum(c.sobra_gerada)]);
      linhas.push(['Chegou', G.fmtNum(c.recebido)]);
      if (c.falta) linhas.push(['Falta', `${G.fmtNum(c.falta)} (justificado ${G.fmtNum(c.falta_justificada)})`]);
      if (c.excesso) linhas.push(['A mais', G.fmtNum(c.excesso)]);
    }
    if (c.recusas) linhas.push(['Recusas', String(c.recusas)]);
    return `<dl class="dados">${linhas.map(([k, v]) => `<dt>${G.esc(k)}</dt><dd>${G.esc(v ?? '—')}</dd>`).join('')}</dl>`;
  }

  function cartaoLote(c, codGaiola, status) {
    return `<div class="card pilha">
      <div class="cab-gaiola">
        <div style="min-width:0">
          ${c ? G.cabecalhoLote(c, { tamanho: 'grande' })
            : `<div class="lote-cab lote-grande"><div class="lote-peca">Gaiola vazia</div><div><span class="lote-cod">${G.esc(G.nomeGaiola(codGaiola || ''))}</span></div></div>`}
        </div>
        <div style="text-align:right;flex:none">
          ${G.seloStatus(status)}
          ${c ? `<div class="muted pequeno" style="margin-top:6px">${G.haQuanto(ultimoMovimento(c))}</div>` : ''}
        </div>
      </div>
      ${c ? passos(c) : ''}
    </div>`;
  }

  async function fotoEtiqueta(c, alvo) {
    if (!c.foto_etiqueta || !alvo) return;
    try {
      const { data, error } = await G.sb.storage.from('etiquetas').createSignedUrl(c.foto_etiqueta, 3600);
      if (error) throw error;
      alvo.innerHTML = `<div class="titulo-secao">Foto da etiqueta azul</div><a href="${data.signedUrl}" target="_blank" rel="noopener"><img class="foto-prev" src="${data.signedUrl}" alt="Foto da etiqueta azul"></a>`;
    } catch (_) {
      alvo.innerHTML = '<p class="muted pequeno">Não consegui abrir a foto da etiqueta.</p>';
    }
  }

  // Alarmes deste lote: quem mandou vê se a outra ponta viu
  async function alarmesDoLote(c, box) {
    if (!box) return;
    try {
      const ls = await G.q(G.sb.from('gaiola_alarmes').select('*').eq('ciclo_id', c.id).order('criado_em', { ascending: false }));
      if (!ls.length) return;
      box.innerHTML = `<div class="card"><div class="titulo-secao">Alarmes deste lote</div>${ls.map((a) => `
        <div style="padding:6px 0;border-bottom:1px solid var(--line)"><strong>${G.esc(a.titulo)}</strong>
          <div class="pequeno muted">Enviado ${G.fmtDataHora(a.criado_em)}${a.criado_por ? ' por ' + G.esc(a.criado_por) : ''}</div>
          <div class="pequeno">${statusAlarme(a)}</div></div>`).join('')}</div>`;
    } catch (_) {}
  }

  async function telaVer(alvo, eu, erro, ler) {
    let v;
    try {
      v = await G.rpc('gaiola_ver', alvo);
    } catch (e) {
      return telaMensagem({ titulo: alvo.p_gaiola ? G.nomeGaiola(alvo.p_gaiola) : 'Lote', texto: erro || e.message, botoes: [{ texto: 'Ler outra gaiola', classe: 'btn-primario', acao: abrirLeitor }, { texto: 'Início', acao: () => irPara('') }] });
    }
    const c = v.ciclo;
    let aviso = '';
    if (!eu) {
      aviso = `<div class="aviso atencao"><strong>Este celular não está pareado.</strong> Só dá para ver a gaiola.
        Para registrar as etapas, use o celular do setor (ou pareie este em Admin › Celulares).</div>
        <button class="btn btn-grande" data-entrar>Entrar com usuário e PIN</button>`;
    }
    else if (erro) aviso = `<div class="aviso erro">${G.esc(erro)}</div>`;
    else if (ler && !ler.pode_agir) {
      const vez = ler.setor_da_vez ? G.setorNome(ler.setor_da_vez).toUpperCase() : null;
      const daVez = ler.setor_da_vez === 'retrabalho' ? 'no' : 'na';
      aviso = `<div class="aviso atencao"><strong>Este aparelho é ${G.esc(G.daSetor(ler.meu_setor).toUpperCase())}</strong> — ${vez ? `o lote está ${daVez} ${G.esc(vez)}.` : 'este lote já foi encerrado.'}</div>`;
    }
    app.innerHTML = `<div class="pagina-estreita pilha">
      ${cartaoLote(c, v.gaiola, v.status)}
      ${!c ? `<div class="card"><p class="muted">${v.situacao && v.situacao !== 'ativa'
          ? `Tag marcada como <strong>${G.esc(v.situacao.toUpperCase())}</strong>.`
          : 'Gaiola vazia: a tag está disponível para um novo apontamento da Produção.'}</p></div>` : ''}
      ${aviso}
      ${eu ? cardAjusteAdmin(c) : ''}
      ${c && eu ? '<div data-alarmes-lote></div>' : ''}
      ${c ? `<div class="card"><div class="titulo-secao">Dados</div>${dadosCiclo(c)}</div>
             ${c.foto_etiqueta && eu ? '<div class="card" data-foto><span class="carregando"></span></div>' : ''}
             <div class="card"><div class="titulo-secao">Linha do tempo</div>${linhaTempo(c)}</div>` : ''}
      <div class="acoes-rodape">
        <button class="btn btn-grande" data-ler>Ler outra gaiola</button>
        ${eu ? '<button class="btn btn-fantasma" data-inicio>Início</button>' : ''}
      </div>
    </div>`;
    const be = G.$('[data-entrar]', app);
    if (be) be.addEventListener('click', () => { desenharCab(null); telaEntrar(); });
    G.$('[data-ler]', app).addEventListener('click', abrirLeitor);
    const bi = G.$('[data-inicio]', app);
    if (bi) bi.addEventListener('click', () => irPara(''));
    if (c && eu) fotoEtiqueta(c, G.$('[data-foto]', app));
    if (c && eu) alarmesDoLote(c, G.$('[data-alarmes-lote]', app));
    if (c && eu) ligarAjusteAdmin(c);
  }

  // =================================================================
  // Telas de AÇÃO
  // =================================================================
  function telaAcao(ler, eu, lidaNaMao) {
    if (ler.status === 'vazia') return formAbrir(ler.gaiola, eu);
    const c = ler.ciclo;
    C.tela = 'acao';
    switch (c.status) {
      case 'aguardando_jateamento': return telaLiberar(c);
      case 'correcao_producao': return formCorrigir(c, lidaNaMao);
      case 'disponivel_esmaltacao': return telaEsmaltar(c, lidaNaMao);
      case 'pendente_justificativa': return formJustificar(c);   // Retrabalho
      case 'em_esmaltacao':
      case 'aguardando_embalagem': return telaExpedicao(c);
      default: return telaVer({ p_ciclo: c.id }, eu, null, { ...ler, pode_agir: false });
    }
  }

  // Esqueleto comum: cartão do lote + aviso de erro + conteúdo + "mais dados"
  function montarAcao(c, codGaiola, status, conteudo) {
    app.innerHTML = `<div class="pagina-estreita pilha">
      ${cartaoLote(c, codGaiola, status)}
      <div class="aviso erro oculto" data-erro-tela role="alert"></div>
      ${conteudo}
      ${c ? `<details class="card mais-dados"><summary>Dados e linha do tempo</summary>${dadosCiclo(c)}<div style="height:14px"></div>${linhaTempo(c)}</details>` : ''}
      ${cardAjusteAdmin(c)}
      <button class="btn btn-fantasma btn-bloco" data-voltar>Voltar sem registrar</button>
    </div>`;
    G.$('[data-voltar]', app).addEventListener('click', () => irPara(''));
    ligarAjusteAdmin(c);
  }

  // =================================================================
  // AJUSTE DO ADMIN (08/12/2026): no celular Admin, modificar um lote depois da etapa,
  // sem contar como erro e sem aparecer para os setores (sql/ajuste_admin.sql).
  // =================================================================
  function voltarDesc(c) {
    if (!c || c.status === 'cancelada') return null;
    if (c.expedicao_em) return `Desfaz a conferência da Expedição: o lote volta para "${c.recebido_em ? 'Aguardando embalagem' : 'Em esmaltação'}" e o que o Retrabalho já abateu volta para o saldo do dia.`;
    if (c.status === 'aguardando_embalagem') return 'Desfaz o recebimento da Expedição: volta para "Em esmaltação".';
    if (c.status === 'em_esmaltacao' && c.origem === 'externa') return 'Apaga o registro da etiqueta azul (o lote some).';
    if (c.status === 'em_esmaltacao') return 'Desfaz o início da Esmaltação: volta para "Disponível para esmaltar".';
    if (c.status === 'correcao_producao') return 'Desfaz a recusa da Esmaltação: volta para "Disponível" e a recusa não conta como erro.';
    const evs = (c.eventos || []).filter((e) => e.acao === 'liberar_jateamento' || e.acao === 'corrigir');
    const ult = evs.length ? evs[evs.length - 1].acao : null;
    if (c.status === 'disponivel_esmaltacao' && c.jateamento_liberado_em && ult === 'liberar_jateamento') return 'Desfaz a liberação do jateamento: volta para "Aguardando jateamento".';
    if ((c.status === 'aguardando_jateamento' || c.status === 'disponivel_esmaltacao') && !c.recusas) return 'Apaga o apontamento: o lote some e a gaiola fica vazia, como se nunca tivesse sido apontada.';
    return null;
  }

  function cardAjusteAdmin(c) {
    if (!ehAdmDisp() || !c || c.status === 'cancelada') return '';
    const desc = voltarDesc(c);
    return `<div class="card pilha adm-ajuste" data-adm-ajuste>
      <div class="adm-ajuste-tit">Admin · corrigir este lote</div>
      <p class="muted pequeno" style="margin:0">Não conta como erro e não aparece para os setores (fica só no registro do admin).</p>
      <div class="adm-ajuste-bts">
        <button type="button" class="btn" data-adm-dados>Modificar dados</button>
        <button type="button" class="btn" data-adm-voltar ${desc ? '' : 'disabled title="Use Modificar dados"'}>Voltar etapa</button>
        ${c.expedicao_em ? '<button type="button" class="btn" data-adm-recebido>Quantidade real</button>' : ''}
      </div>
    </div>`;
  }

  function ligarAjusteAdmin(c) {
    const box = G.$('[data-adm-ajuste]', app);
    if (!box) return;
    const depois = (r) => {
      if (r && r.apagado) { G.toast('Pronto: apontamento apagado.', 'ok', 4000); return irPara(''); }
      irPara('ciclo=' + encodeURIComponent(c.id));
    };
    box.addEventListener('click', (e) => {
      if (e.target.closest('[data-adm-dados]')) return modalDadosAdmin(c, depois);
      if (e.target.closest('[data-adm-voltar]')) return modalVoltarAdmin(c, depois);
      if (e.target.closest('[data-adm-recebido]')) return modalRecebidoAdmin(c, depois);
    });
  }

  function modalDadosAdmin(c, depois) {
    const interna = c.origem !== 'externa';
    const previsto = (c.quantidade || 0) - (c.excesso || 0);
    const cp = (k, rot, v, extra = '') => `<label class="campo"><span>${rot}</span><input class="input" data-a="${k}" value="${G.esc(v == null ? '' : v)}" ${extra}></label>`;
    G.modal({
      titulo: 'Modificar dados · ' + G.loteCurto(c),
      corpo: `<div class="pilha">
        ${cp('cliente', 'Cliente', c.cliente, 'maxlength="120" autocapitalize="characters"')}
        ${cp('peca', 'Cód. / Peça', c.codigo_peca, 'maxlength="60" autocapitalize="characters"')}
        ${cp('qtd', c.expedicao_em ? 'Quantidade apontada' : 'Quantidade', previsto, 'inputmode="numeric" pattern="[0-9]*" maxlength="7"')}
        ${interna ? cp('quem', 'Quem fez a gaiola', c.quem_fez, 'maxlength="60"') + cp('pre', 'Pré-inspeção aprovado por', c.pre_inspecao_por, 'maxlength="60"') : ''}
        ${interna ? `<label class="campo"><span>Destino</span><select class="input" data-a="destino">
            <option value="esmaltar" ${c.destino !== 'jatear' ? 'selected' : ''}>LIBERAR</option>
            <option value="jatear" ${c.destino === 'jatear' ? 'selected' : ''}>JATEAR</option></select></label>` : ''}
        ${c.expedicao_em ? `<p class="muted pequeno" style="margin:0">A Expedição já conferiu (chegaram ${G.fmtNum(c.recebido)}). Mudar a quantidade ou a peça refaz a conta da falta/sobra.</p>` : ''}
      </div>`,
      botoes: [
        { texto: 'Cancelar' },
        { texto: 'Salvar', classe: 'btn-primario', acao: async (m) => {
          const v = (k) => { const el = G.$(`[data-a="${k}"]`, m.el); return el ? el.value.trim() : null; };
          const qtd = v('qtd');
          if (!/^[0-9]+$/.test(qtd || '') || Number(qtd) < 1) throw new Error('Quantidade precisa ser um número maior que zero.');
          const r = await G.rpc('gaiola_admin_ajustar_dados', {
            p_token: G.token(), p_ciclo: c.id, p_cliente: v('cliente'), p_codigo_peca: (v('peca') || '').toUpperCase(), p_quantidade: Number(qtd),
            p_quem_fez: interna ? v('quem') : null, p_pre_inspecao_por: interna ? v('pre') : null, p_destino: interna ? v('destino') : null,
          });
          G.toast(r.nada ? 'Nada mudou.' : 'Lote corrigido (sem registrar erro).', 'ok');
          if (!r.nada) depois(r);
        } },
      ],
    });
  }

  function modalVoltarAdmin(c, depois) {
    const desc = voltarDesc(c);
    if (!desc) return G.toast('Esse lote já teve recusa e correção: use "Modificar dados".', 'erro', 5000);
    G.modal({
      titulo: 'Voltar etapa · ' + G.loteCurto(c),
      corpo: `<p>${G.esc(desc)}</p><p class="muted pequeno">Não conta como erro e não aparece para os setores.</p>`,
      botoes: [
        { texto: 'Cancelar' },
        { texto: 'Voltar etapa', classe: 'btn-perigo', acao: async () => {
          const r = await G.rpc('gaiola_admin_voltar_etapa', { p_token: G.token(), p_ciclo: c.id });
          if (!r.apagado) G.toast(`${r.resumo}.`, 'ok', 4000);
          depois(r);
        } },
      ],
    });
  }

  function modalRecebidoAdmin(c, depois) {
    const previsto = (c.quantidade || 0) - (c.excesso || 0);
    G.modal({
      titulo: 'Quantidade real · ' + G.loteCurto(c),
      corpo: `<div class="pilha">
        <p class="muted" style="margin:0">Prevista: <strong>${G.fmtNum(previsto)}</strong> · a Expedição digitou <strong>${G.fmtNum(c.recebido)}</strong>.</p>
        <label class="campo"><span>Quantidade real certa</span>
          <input class="input input-grande num" data-a="rec" inputmode="numeric" pattern="[0-9]*" maxlength="7" value="${c.recebido == null ? '' : c.recebido}"></label>
        <p class="muted pequeno" style="margin:0">Refaz a falta/sobra e o abatimento do Retrabalho do dia.</p>
      </div>`,
      botoes: [
        { texto: 'Cancelar' },
        { texto: 'Salvar', classe: 'btn-primario', acao: async (m) => {
          const t = G.$('[data-a="rec"]', m.el).value.trim();
          if (!/^[0-9]+$/.test(t)) throw new Error('Digite a quantidade real (número).');
          const r = await G.rpc('gaiola_admin_ajustar_recebido', { p_token: G.token(), p_ciclo: c.id, p_recebido: Number(t) });
          if (r.nada) { G.toast('Nada mudou.', 'ok'); return; }
          G.toast(r.falta ? `Corrigido: falta ${G.fmtNum(r.falta)} (${G.fmtNum(r.falta_justificada)} já do retrabalho).` : r.excesso ? `Corrigido: ${G.fmtNum(r.excesso)} a mais.` : 'Corrigido: chegou certo.', 'ok', 5000);
          depois(r);
        } },
      ],
    });
  }

  // Início do celular Admin: achar um lote já concluído (a tag já pode estar em outro lote)
  function cardBuscaLoteAdmin() {
    return `<details class="card adm-busca" data-adm-busca>
      <summary><strong>Procurar lote já concluído</strong> <span class="muted pequeno">— para corrigir</span></summary>
      <div class="linha" style="margin-top:10px;flex-wrap:nowrap"><input class="input" data-adm-q placeholder="Peça, cliente ou nº da tag" autocapitalize="characters" autocomplete="off">
        <button type="button" class="btn" data-adm-buscar>Buscar</button></div>
      <div data-adm-res style="margin-top:8px"></div>
    </details>`;
  }
  function ligarBuscaLoteAdmin() {
    const box = G.$('[data-adm-busca]', app);
    if (!box) return;
    const res = G.$('[data-adm-res]', box), inp = G.$('[data-adm-q]', box);
    const buscar = async () => {
      const termo = inp.value.trim().replace(/[^0-9A-Za-zÀ-ú .\-/]/g, '').slice(0, 40);
      res.innerHTML = '<span class="carregando"></span>';
      try {
        let q = G.sb.from('gaiola_ciclos').select('id, codigo, gaiola, numero, origem, cliente, codigo_peca, quantidade, status, data_apontamento')
          .neq('status', 'cancelada').order('aberto_em', { ascending: false }).limit(25);
        if (termo) {
          const n = termo.replace(/[^0-9]/g, '');
          const t = termo.replace(/[,()]/g, '');
          q = q.or([`codigo_peca.ilike.*${t}*`, `cliente.ilike.*${t}*`].concat(n ? [`gaiola.eq.TAG-NFC-${Number(n)}`] : []).join(','));
        }
        const ls = await G.q(q);
        res.innerHTML = ls.length ? ls.map((c) => `<button type="button" class="adm-lote" data-ciclo="${G.esc(c.id)}">
            ${G.cabecalhoLote(c)}<span class="selo sem-ponto">${G.esc(G.statusInfo(c.status).nome)}</span></button>`).join('')
          : '<p class="muted pequeno">Nenhum lote encontrado.</p>';
      } catch (e) { res.innerHTML = `<p class="aviso erro">${G.esc(e.message)}</p>`; }
    };
    box.addEventListener('toggle', () => { if (box.open && !res.innerHTML) buscar(); });
    G.$('[data-adm-buscar]', box).addEventListener('click', buscar);
    inp.addEventListener('keydown', (e) => { if (e.key === 'Enter') buscar(); });
    res.addEventListener('click', (e) => { const b = e.target.closest('[data-ciclo]'); if (b) irPara('ciclo=' + encodeURIComponent(b.dataset.ciclo)); });
  }

  function mostrarErro(msg) {
    const box = G.$('[data-erro-tela]', app);
    if (!box) return G.toast(msg, 'erro', 6000);
    box.textContent = msg;
    box.classList.toggle('oculto', !msg);
    if (msg) box.scrollIntoView({ behavior: 'smooth', block: 'center' });
  }
  // Executa uma RPC: trava os botões, só mostra sucesso com resposta OK do banco.
  async function executar(btn, fn, sucesso) {
    if (btn.disabled) return;
    const botoes = G.$$('button', app);
    const txt = btn.innerHTML;
    botoes.forEach((b) => (b.disabled = true));
    btn.innerHTML = '<span class="carregando"></span> Registrando…';
    mostrarErro('');
    try {
      const r = await fn();
      telaSucesso(typeof sucesso === 'function' ? await sucesso(r) : sucesso);
    } catch (e) {
      botoes.forEach((b) => (b.disabled = false));
      btn.innerHTML = txt;
      mostrarErro(e.message);
      G.vibrar([80, 60, 80]);
      G.bipe('erro');
    }
  }
  const val = (raiz, k) => { const el = G.$(`[data-f="${k}"]`, raiz); return el ? el.value.trim() : ''; };
  const exigir = (v, rotulo) => { if (!v) throw new Error(`Preencha "${rotulo}".`); return v; };
  const campo = ({ k, rotulo, valor = '', lista = '', numerico = false, grande = false, erro = false, ajuda = '', max = 120, placeholder = '' }) => `
    <label class="campo ${erro ? 'campo-erro' : ''}"><span>${G.esc(rotulo)}${erro ? ' — recusado' : ''}</span>
      <input class="input ${grande ? 'input-grande' : ''}" data-f="${k}" value="${G.esc(valor)}" ${lista ? `list="${lista}"` : ''}
        ${numerico ? 'inputmode="numeric" pattern="[0-9]*"' : ''} maxlength="${max}" autocomplete="off" autocapitalize="${numerico ? 'off' : 'characters'}" placeholder="${G.esc(placeholder)}">
      ${ajuda ? `<small>${ajuda}</small>` : ''}
    </label>`;
  const alertaChegada = () => { G.vibrar([250, 100, 250, 100, 250]); G.bipe('erro'); };

  // ---------------- PRODUÇÃO: abrir gaiola ----------------
  // Botão do destino "esmaltar" aparece como LIBERAR (pedido 07/12/2026); no banco continua 'esmaltar'.
  const ROTULO_DESTINO = { esmaltar: 'LIBERAR', jatear: 'JATEAR' };
  async function formAbrir(gaiola, eu) {
    C.tela = 'acao';
    try { await carregarCadastros(); } catch (e) { return telaMensagem({ titulo: 'Sem conexão', texto: e.message, botoes: [{ texto: 'Tentar de novo', classe: 'btn-primario', acao: rota }] }); }
    montarAcao(null, gaiola, 'vazia', `
      <div class="card pilha" data-form>
        <h2>Novo apontamento</h2>
        ${campo({ k: 'cliente', rotulo: 'Cliente', lista: 'dl-cli' })}
        ${campo({ k: 'codigo_peca', rotulo: 'Cód. / Peça', lista: 'dl-pec', max: 60 })}
        ${campo({ k: 'quantidade', rotulo: 'Quantidade', numerico: true, grande: true, max: 7 })}
        ${campo({ k: 'quem_fez', rotulo: 'Quem fez a gaiola', lista: 'dl-nomes', max: 60 })}
        ${campo({ k: 'pre_inspecao_por', rotulo: 'Pré-inspeção aprovado por', lista: 'dl-nomes', max: 60 })}
        <p class="muted pequeno">Apontado por <strong>${G.esc(eu.nome)}</strong> · agora</p>
        <div class="titulo-secao" style="margin-top:6px">Destino — escolha um</div>
        <div class="destinos" data-destinos>
          <button type="button" class="btn btn-grande btn-esmaltar" data-destino="esmaltar">LIBERAR</button>
          <button type="button" class="btn btn-grande btn-jatear" data-destino="jatear">JATEAR</button>
        </div>
        <button type="button" class="btn btn-grande btn-primario btn-confirmar" data-confirmar>Confirmar apontamento</button>
      </div>`);
    const f = G.$('[data-form]', app);
    ligarClientePeca(f);
    // O destino só é escolhido no toque; quem grava é o "Confirmar apontamento" (pedido 05/12).
    let destino = null;
    const bConfirmar = G.$('[data-confirmar]', f);
    G.$$('[data-destino]', f).forEach((b) => b.addEventListener('click', () => {
      destino = b.dataset.destino;
      G.$('[data-destinos]', f).classList.add('com-escolha');
      G.$$('[data-destino]', f).forEach((x) => {
        const sim = x === b;
        x.classList.toggle('escolhido', sim);
        x.setAttribute('aria-pressed', sim ? 'true' : 'false');
        x.textContent = (sim ? '✓ ' : '') + ROTULO_DESTINO[x.dataset.destino];
      });
      bConfirmar.textContent = `Confirmar apontamento → ${ROTULO_DESTINO[destino]}`;
      mostrarErro('');
      G.vibrar(30);
    }));
    bConfirmar.addEventListener('click', () => {
      if (!destino) { mostrarErro('Escolha o destino: LIBERAR ou JATEAR.'); G.vibrar([60, 60, 60]); return; }
      const b = bConfirmar;
      executar(b, async () => {
        const d = {
          cliente: exigir(val(f, 'cliente'), 'Cliente'),
          peca: exigir(val(f, 'codigo_peca').toUpperCase(), 'Cód. / Peça'),
          qtd: inteiro(val(f, 'quantidade')),
          quem: exigir(val(f, 'quem_fez'), 'Quem fez a gaiola'),
          pre: exigir(val(f, 'pre_inspecao_por'), 'Pré-inspeção aprovado por'),
        };
        if (!(d.qtd > 0)) throw new Error('Informe a quantidade (número maior que zero).');
        const id = await G.rpc('gaiola_producao_abrir', {
          p_token: G.token(), p_gaiola: gaiola, p_cliente: d.cliente, p_codigo_peca: d.peca, p_quantidade: d.qtd,
          p_quem_fez: d.quem, p_pre_inspecao_por: d.pre, p_destino: destino,
        });
        G.guardarNomes(d.quem, d.pre);
        let lote = '';
        try { lote = (await G.q(G.sb.from('gaiola_ciclos').select('codigo').eq('id', id).single())).codigo; } catch (_) {}
        return { ...d, lote };
      }, (d) => ({
        titulo: destino === 'jatear' ? 'Gaiola apontada → JATEAR' : 'Gaiola apontada → LIBERAR',
        texto: destino === 'jatear' ? 'Fica bloqueada para a Esmaltação até a Produção ler a tag de novo e liberar.' : 'Já aparece para a Esmaltação.',
        detalhes: [['Quantidade', G.fmtNum(d.qtd)]],
        lote: { codigo_peca: d.peca, cliente: d.cliente, gaiola, codigo: d.lote, data_apontamento: G.hojeSP(), origem: 'interna' },
      }));
    });
    setTimeout(() => { const i = G.$('[data-f="cliente"]', f); if (i) i.focus(); }, 100);
  }

  // ---------------- PRODUÇÃO: liberar jateamento ----------------
  function telaLiberar(c) {
    montarAcao(c, c.gaiola, c.status, `
      <div class="card pilha">
        <div class="aviso atencao">Aguardando jateamento ${G.esc(G.haQuanto(c.producao_em))}. Depois de jatear, libere para a Esmaltação.</div>
        <dl class="dados"><dt>Cliente</dt><dd>${G.esc(c.cliente)}</dd><dt>Peça</dt><dd>${G.esc(c.codigo_peca)}</dd><dt>Quantidade</dt><dd>${G.fmtNum(c.quantidade)}</dd></dl>
        <button class="btn btn-primario btn-grande" data-liberar>Liberar para esmaltar</button>
      </div>`);
    const b = G.$('[data-liberar]', app);
    b.addEventListener('click', () => executar(b,
      () => G.rpc('gaiola_producao_liberar_jateamento', { p_token: G.token(), p_gaiola: c.gaiola }),
      { titulo: 'Liberada para esmaltar', texto: 'Já aparece para a Esmaltação.', lote: c, detalhes: [['Quantidade', G.fmtNum(c.quantidade)]] }));
  }

  // ---------------- PRODUÇÃO: corrigir após recusa ----------------
  // Correção da recusa: só com a gaiola lida na mão (tag NFC ou QR da etiqueta de reserva).
  // Pela lista ou pelo alarme, mostra o que está errado e pede para bipar a gaiola.
  function formCorrigir(c, lidaNaMao) {
    const rec = c.ultima_recusa || {};
    const recusados = new Set(rec.campos || []);
    if (!lidaNaMao) {
      const nomes = { cliente: 'Cliente', codigo_peca: 'Cód. / Peça', quantidade: 'Quantidade', quem_fez: 'Quem fez a gaiola', pre_inspecao_por: 'Pré-inspeção' };
      montarAcao(c, c.gaiola, c.status, `
        <div class="aviso erro"><strong>Recusada pela Esmaltação</strong>${rec.por ? ` — ${G.esc(rec.por)}, ${G.esc(G.haQuanto(rec.em))}` : ''}<br>
          Motivo: ${G.esc(rec.motivo || '—')}</div>
        <div class="card pilha">
          <div class="titulo-secao" style="margin:0">O que está errado</div>
          <dl class="dados">${[...recusados].map((k) => `<dt style="color:var(--vermelho)">${G.esc(nomes[k] || k)}</dt><dd>${G.esc(String(c[k] ?? '—'))}</dd>`).join('') || '<dt>—</dt><dd>—</dd>'}</dl>
          <div class="aviso atencao"><strong>Vá até a gaiola ${G.esc(G.nomeGaiola(c.gaiola))} e bipe a tag</strong> para corrigir. Encoste o celular na tag ou leia o QR da etiqueta de reserva.</div>
          <button class="btn btn-grande btn-primario" data-ler-tag>Bipar a gaiola ${G.esc(G.nomeGaiola(c.gaiola))}</button>
        </div>`);
      G.$('[data-ler-tag]', app).addEventListener('click', abrirLeitor);
      nfcNaTrava(c.gaiola);
      return;
    }
    alertaChegada();
    montarAcao(c, c.gaiola, c.status, `
      <div class="aviso erro"><strong>Recusada pela Esmaltação</strong>${rec.por ? ` — ${G.esc(rec.por)}, ${G.esc(G.haQuanto(rec.em))}` : ''}<br>
        Motivo: ${G.esc(rec.motivo || '—')}</div>
      <div class="card pilha" data-form>
        <h2>Corrigir os dados</h2>
        ${campo({ k: 'cliente', rotulo: 'Cliente', valor: c.cliente, lista: 'dl-cli', erro: recusados.has('cliente') })}
        ${campo({ k: 'codigo_peca', rotulo: 'Cód. / Peça', valor: c.codigo_peca, lista: 'dl-pec', max: 60, erro: recusados.has('codigo_peca') })}
        ${campo({ k: 'quantidade', rotulo: 'Quantidade', valor: c.quantidade, numerico: true, grande: true, max: 7, erro: recusados.has('quantidade') })}
        ${campo({ k: 'quem_fez', rotulo: 'Quem fez a gaiola', valor: c.quem_fez, lista: 'dl-nomes', max: 60, erro: recusados.has('quem_fez') })}
        ${campo({ k: 'pre_inspecao_por', rotulo: 'Pré-inspeção aprovado por', valor: c.pre_inspecao_por, lista: 'dl-nomes', max: 60, erro: recusados.has('pre_inspecao_por') })}
        ${c.folha_fechada ? `<label class="campo"><span>Justificativa — a folha de ${G.esc(G.fmtData(c.data_apontamento))} já foi fechada</span>
          <textarea class="input" data-f="justificativa" maxlength="300" style="min-height:80px;font-family:inherit"></textarea>
          <small>Obrigatória se mudar algum dado.</small></label>` : ''}
        <button class="btn btn-primario btn-grande" data-corrigir>Corrigir e devolver para a Esmaltação</button>
      </div>`);
    const f = G.$('[data-form]', app);
    carregarCadastros().then(() => ligarClientePeca(f)).catch(() => {});
    const b = G.$('[data-corrigir]', f);
    b.addEventListener('click', () => executar(b, async () => {
      const qtd = inteiro(val(f, 'quantidade'));
      if (!(qtd > 0)) throw new Error('Informe a quantidade (número maior que zero).');
      const quem = exigir(val(f, 'quem_fez'), 'Quem fez a gaiola'), pre = exigir(val(f, 'pre_inspecao_por'), 'Pré-inspeção aprovado por');
      await G.rpc('gaiola_producao_corrigir', {
        p_token: G.token(), p_gaiola: c.gaiola,
        p_cliente: exigir(val(f, 'cliente'), 'Cliente'), p_codigo_peca: exigir(val(f, 'codigo_peca').toUpperCase(), 'Cód. / Peça'),
        p_quantidade: qtd, p_quem_fez: quem, p_pre_inspecao_por: pre,
        p_justificativa: val(f, 'justificativa') || null,
      });
      G.guardarNomes(quem, pre);
    }, { titulo: 'Corrigida', texto: 'A gaiola voltou para a Esmaltação.', lote: c }));
  }

  // ---------------- PRODUÇÃO ou ESMALTAÇÃO: corrigir quantidade (chegou a mais) ----------------
  // ---------------- ESMALTAÇÃO: iniciar ou recusar ----------------
  // Só com a gaiola lida na mão (tag NFC ou QR da etiqueta de reserva).
  function telaEsmaltar(c, lidaNaMao) {
    if (!lidaNaMao) {
      montarAcao(c, c.gaiola, c.status, `
        <div class="card pilha">
          <dl class="dados" style="font-size:1.05rem">
            <dt>Cliente</dt><dd>${G.esc(c.cliente)}</dd><dt>Peça</dt><dd>${G.esc(c.codigo_peca)}</dd><dt>Quantidade</dt><dd>${G.fmtNum(c.quantidade)}</dd>
          </dl>
          <div class="aviso atencao"><strong>Leia a tag da gaiola ${G.esc(G.nomeGaiola(c.gaiola))}</strong> para iniciar ou recusar. Encoste o celular na tag ou leia o QR da etiqueta de reserva.</div>
          <button class="btn btn-grande btn-esmaltar" data-ler-tag>Ler a tag</button>
        </div>`);
      G.$('[data-ler-tag]', app).addEventListener('click', abrirLeitor);
      nfcNaTrava(c.gaiola);
      return;
    }
    montarAcao(c, c.gaiola, c.status, `
      <div class="card pilha" data-form>
        <dl class="dados" style="font-size:1.05rem">
          <dt>Cliente</dt><dd>${G.esc(c.cliente)}</dd><dt>Peça</dt><dd>${G.esc(c.codigo_peca)}</dd>
          <dt>Quantidade</dt><dd>${G.fmtNum(c.quantidade)}</dd><dt>Quem fez</dt><dd>${G.esc(c.quem_fez)}</dd>
          <dt>Pré-inspeção</dt><dd>${G.esc(c.pre_inspecao_por)}</dd><dt>Apontado</dt><dd>${G.esc(c.producao_por)} · ${G.fmtDataHora(c.producao_em)}</dd>
        </dl>
        ${c.recusas ? `<div class="aviso atencao">Já foi recusada ${c.recusas} vez${c.recusas > 1 ? 'es' : ''} e corrigida pela Produção.</div>` : ''}
        <button class="btn btn-grande btn-esmaltar" data-iniciar>Iniciar esmaltação</button>
        <button class="btn btn-grande btn-contorno-vermelho" data-recusar>Recusar (dados errados)</button>
      </div>`);
    const bi = G.$('[data-iniciar]', app);
    bi.addEventListener('click', () => executar(bi,
      () => G.rpc('gaiola_esmaltacao_iniciar', { p_token: G.token(), p_gaiola: null, p_ciclo: c.id }),
      { titulo: 'Esmaltação iniciada', texto: 'Já aparece no telão da Expedição.', lote: c, detalhes: [['Quantidade', G.fmtNum(c.quantidade)]] }));
    G.$('[data-recusar]', app).addEventListener('click', () => formRecusar(c));
  }

  function formRecusar(c) {
    montarAcao(c, c.gaiola, c.status, `
      <div class="card pilha" data-form>
        <h2>Recusar a gaiola</h2>
        <p class="muted">Marque o que está errado na gaiola. Ela volta para a Produção corrigir.</p>
        <div class="checks campos-recusa">${RECUSAVEIS.map(([k, t]) => `<label class="check"><input type="checkbox" value="${k}"> ${G.esc(t)} <span>${G.esc(String(c[k] ?? ''))}</span></label>`).join('')}</div>
        <label class="campo"><span>Motivo</span>
          <textarea class="input" data-f="motivo" maxlength="300" style="min-height:80px;font-family:inherit" placeholder="Ex.: a peça na gaiola é 401-2, não 401-1"></textarea></label>
        <button class="btn btn-grande btn-perigo" data-enviar>Recusar e devolver para a Produção</button>
      </div>`);
    const f = G.$('[data-form]', app);
    G.$('[data-voltar]', app).replaceWith(G.el('<button class="btn btn-fantasma btn-bloco" data-voltar2>Voltar</button>'));
    G.$('[data-voltar2]', app).addEventListener('click', () => telaEsmaltar(c, true));
    const b = G.$('[data-enviar]', f);
    b.addEventListener('click', () => executar(b, () => {
      const campos = G.$$('.campos-recusa input:checked', f).map((i) => i.value);
      if (!campos.length) throw new Error('Marque pelo menos um campo errado.');
      return G.rpc('gaiola_esmaltacao_recusar', { p_token: G.token(), p_gaiola: c.gaiola, p_campos: campos, p_motivo: exigir(val(f, 'motivo'), 'Motivo') });
    }, { tipo: 'atencao', titulo: 'Gaiola recusada', texto: 'Voltou para a Produção corrigir. Os celulares da Produção estão sendo alarmados até alguém tocar em "Recebido".', lote: c }));
  }

  // ---------------- ESMALTAÇÃO: justificar falta ----------------
  // ---------------- RETRABALHO: justificar a falta (pode ser em partes) ----------------
  // Desde 05/12/2026 quem justifica é o Retrabalho (antes era a Esmaltação). "Recuperadas" fica
  // separado no topo, em verde: não é perda, volta para o lote (soma no que chegou e baixa a falta).
  async function formJustificar(c) {
    let cad;
    try { cad = await carregarCadastros(); } catch (e) { return telaMensagem({ titulo: 'Sem conexão', texto: e.message, botoes: [{ texto: 'Tentar de novo', classe: 'btn-primario', acao: rota }] }); }
    const pend = (c.falta || 0) - (c.falta_justificada || 0);
    const recup = cad.motivos.find((m) => m.nao_e_perda);   // "Recuperadas" foi desativado em 07/12: não aparece
    // quanto da falta o retrabalho apontado já cobriu (justificativa automática)
    let doRet = 0;
    try { doRet = (await G.q(G.sb.from('gaiola_justificativas').select('quantidade').eq('ciclo_id', c.id).eq('automatica', true))).reduce((t, j) => t + j.quantidade, 0); } catch (_) {}
    const opcoes = cad.motivos.filter((m) => !m.nao_e_perda).map((m) => `<option value="${m.id}" data-texto="${m.exige_texto ? 1 : 0}">${G.esc(m.nome)}</option>`).join('');
    montarAcao(c, c.gaiola || c.codigo, c.status, `
      <div class="aviso erro"><strong>Faltam ${G.fmtNum(pend)} peças para justificar.</strong> Faltaram ${G.fmtNum(c.falta)}${doRet ? ` · ${G.fmtNum(doRet)} do retrabalho` : ''} · previsto ${G.fmtNum(c.quantidade)}, chegou ${G.fmtNum(c.recebido)} na Expedição${c.expedicao_em ? ' (' + G.esc(G.haQuanto(c.expedicao_em)) + ')' : ''}.
        ${c.falta_justificada - doRet > 0 ? `<br>Já justificado na mão: ${G.fmtNum(c.falta_justificada - doRet)}.` : ''}</div>
      <div class="card pilha" data-form>
        <h2>Justificar a falta</h2>
        ${recup ? `<div class="recup-linha">
          <label for="recup-qtd"><strong>${G.esc(recup.nome)}</strong><small>Não é perda: as peças voltam para o lote.</small></label>
          <input class="input num" id="recup-qtd" data-recup inputmode="numeric" pattern="[0-9]*" placeholder="0">
        </div>` : ''}
        <div class="titulo-secao" style="margin-top:4px">Motivos (justificativa manual)</div>
        <div data-linhas></div>
        <button class="btn" data-mais>+ Adicionar motivo</button>
        <div class="contador" data-contador></div>
        <button class="btn btn-primario btn-grande" data-enviar>Enviar justificativa</button>
        <p class="muted pequeno">Pode enviar em partes. O lote encerra quando chegar a 100%.</p>
      </div>`);
    const f = G.$('[data-form]', app), linhas = G.$('[data-linhas]', f), contador = G.$('[data-contador]', f);
    const inRecup = G.$('[data-recup]', f);
    const qtdRecup = () => (inRecup ? inteiro(inRecup.value) || 0 : 0);
    const novaLinha = (qtd = '') => {
      const l = G.el(`<div class="just-linha">
        <select class="input" data-motivo><option value="">Motivo…</option>${opcoes}</select>
        <input class="input num" data-qtd inputmode="numeric" pattern="[0-9]*" placeholder="Qtd" value="${qtd}">
        <button class="btn" data-tirar aria-label="Tirar linha">✕</button>
        <input class="input obs oculto" data-obs maxlength="200" placeholder="Descreva o motivo">
      </div>`);
      G.$('[data-motivo]', l).addEventListener('change', (e) => {
        const precisa = e.target.selectedOptions[0] && e.target.selectedOptions[0].dataset.texto === '1';
        G.$('[data-obs]', l).classList.toggle('oculto', !precisa);
      });
      G.$('[data-qtd]', l).addEventListener('input', contar);
      G.$('[data-tirar]', l).addEventListener('click', () => { l.remove(); contar(); });
      linhas.appendChild(l);
      contar();
    };
    function contar() {
      const soma = G.$$('[data-qtd]', linhas).reduce((s, i) => s + (inteiro(i.value) || 0), 0) + qtdRecup();
      contador.className = 'contador' + (soma === pend ? ' completo' : soma > pend ? ' passou' : '');
      contador.innerHTML = `<span>Justificado ${G.fmtNum(soma)} de ${G.fmtNum(pend)}</span><span>${soma > pend ? 'passou!' : soma === pend ? '100%' : 'faltam ' + G.fmtNum(pend - soma)}</span>`;
    }
    if (inRecup) inRecup.addEventListener('input', contar);
    G.$('[data-mais]', f).addEventListener('click', () => novaLinha());
    novaLinha();
    const b = G.$('[data-enviar]', f);
    b.addEventListener('click', () => executar(b, () => {
      const itens = [];
      if (inRecup && inRecup.value.trim() && !(inteiro(inRecup.value) >= 0)) throw new Error('Recuperadas: digite só números.');
      if (qtdRecup() > 0) itens.push({ motivo_id: recup.id, quantidade: qtdRecup(), obs: null });
      G.$$('.just-linha', linhas).forEach((l, i) => {
        const sel = G.$('[data-motivo]', l), qtxt = G.$('[data-qtd]', l).value.trim(), q = inteiro(qtxt), obs = G.$('[data-obs]', l).value.trim();
        if (!sel.value && !qtxt) return;   // linha vazia: ignora
        if (!sel.value) throw new Error(`Linha ${i + 1}: escolha o motivo.`);
        if (!(q > 0)) throw new Error(`Linha ${i + 1}: informe a quantidade.`);
        if (sel.selectedOptions[0].dataset.texto === '1' && !obs) throw new Error(`Linha ${i + 1}: descreva o motivo.`);
        itens.push({ motivo_id: Number(sel.value), quantidade: q, obs: obs || null });
      });
      if (!itens.length) throw new Error('Informe as recuperadas ou pelo menos um motivo de perda.');
      const soma = itens.reduce((s, i) => s + i.quantidade, 0);
      if (soma > pend) throw new Error(`A soma (${soma}) passou da falta pendente (${pend}).`);
      return G.rpc('gaiola_retrabalho_justificar', { p_token: G.token(), p_ciclo: c.id, p_itens: itens });
    }, (r) => {
      const det = [];
      if (r.recuperadas) det.push(['Recuperadas (voltaram)', G.fmtNum(r.recuperadas)]);
      if (r.perda) det.push(['Perda justificada agora', G.fmtNum(r.perda)]);
      return r.status === 'encerrada'
        ? { titulo: 'Falta justificada', texto: 'Justificado 100% — lote encerrado.', lote: c, detalhes: det }
        : { tipo: 'atencao', titulo: 'Justificativa enviada', texto: `Ainda faltam ${G.fmtNum(r.pendente)} peças para justificar.`, lote: c, detalhes: det };
    }));
  }

  // ---------------- ESMALTAÇÃO: etiqueta azul (peças de fora, sem tag) ----------------
  async function telaEtiquetaAzul(eu) {
    const d = G.dispositivo();
    if (!d || (d.setor !== 'esmaltacao' && d.setor !== 'admin')) {
      return telaMensagem({ titulo: 'Só no celular da Esmaltação', texto: 'A etiqueta azul é registrada pelo celular pareado da Esmaltação.', botoes: [{ texto: 'Início', classe: 'btn-primario', acao: () => irPara('') }] });
    }
    C.tela = 'acao';
    try { await carregarCadastros(); } catch (e) { return telaMensagem({ titulo: 'Sem conexão', texto: e.message, botoes: [{ texto: 'Tentar de novo', classe: 'btn-primario', acao: rota }] }); }
    let caminho = null, enviando = false, ia = null;
    app.innerHTML = `<div class="pagina-estreita pilha">
      <div class="card pilha">
        <h2>Etiqueta azul — peças de fora</h2>
        <p class="muted">Sem tag: o lote recebe um código EXT-… e já entra em esmaltação.</p>
      </div>
      <div class="aviso erro oculto" data-erro-tela role="alert"></div>
      <div class="card pilha">
        <div class="titulo-secao">1. Foto da etiqueta</div>
        <input type="file" accept="image/*" capture="environment" data-arquivo class="oculto">
        <div data-previa></div>
        <button class="btn btn-grande btn-esmaltar" data-foto>Tirar foto da etiqueta</button>
        <p class="pequeno" data-foto-st></p>
      </div>
      <div class="card pilha" data-form>
        <div class="titulo-secao">2. Dados da etiqueta</div>
        ${campo({ k: 'cliente', rotulo: 'Cliente', lista: 'dl-cli' })}
        ${campo({ k: 'codigo_peca', rotulo: 'Cód. / Peça', lista: 'dl-pec', max: 60 })}
        ${campo({ k: 'quantidade', rotulo: 'Quantidade', numerico: true, grande: true, max: 7 })}
        <button class="btn btn-primario btn-grande" data-registrar>Registrar lote externo</button>
      </div>
      <button class="btn btn-fantasma btn-bloco" data-voltar>Voltar sem registrar</button>
    </div>`;
    G.$('[data-voltar]', app).addEventListener('click', () => irPara(''));
    const f = G.$('[data-form]', app), arquivo = G.$('[data-arquivo]', app), st = G.$('[data-foto-st]', app), bFoto = G.$('[data-foto]', app);
    ligarClientePeca(f);
    // Campo preenchido pela IA fica marcado até a pessoa mexer nele
    f.addEventListener('input', (e) => { const c = e.target.closest('.campo-ia'); if (c) c.classList.remove('campo-ia'); });
    const okFoto = '<span style="color:var(--expedicao);font-weight:700">Foto enviada ✓</span>';

    // Fase 7: a IA (Edge Function ler-etiqueta) lê a foto e SUGERE cliente / peça / quantidade.
    // Só preenche campo vazio; quem confirma é o operador. Se a função não responder, segue à mão.
    async function lerComIA(path) {
      ia = null;
      st.innerHTML = `${okFoto} <span class="carregando"></span> Lendo a etiqueta…`;
      try {
        const r = await G.funcao('ler-etiqueta', { path });
        if (path !== caminho) return; // trocou de foto no meio
        ia = { cliente: r.cliente, codigo_peca: r.codigo_peca, quantidade: r.quantidade, legivel: r.legivel !== false,
               lido: r.lido || null, observacao: r.observacao || null, modelo: r.modelo || null, em: new Date().toISOString() };
        if (!ia.legivel) {
          st.innerHTML = `${okFoto} A leitura automática não conseguiu ler esta etiqueta. Preencha à mão ou tire outra foto.`;
          return;
        }
        const preenchidos = [];
        [['cliente', r.cliente], ['codigo_peca', r.codigo_peca], ['quantidade', r.quantidade]].forEach(([k, v]) => {
          const el = G.$(`[data-f="${k}"]`, f);
          if (v != null && String(v).trim() !== '' && !el.value.trim()) {
            el.value = v;
            el.closest('.campo').classList.add('campo-ia');
            preenchidos.push(k);
          }
        });
        listaPecas(val(f, 'cliente'));
        const avisos = [];
        if (r.cadastrado && r.cliente && r.cadastrado.cliente === false) avisos.push(`o cliente "${r.cliente}" não está no cadastro`);
        if (r.cadastrado && r.codigo_peca && r.cadastrado.codigo_peca === false) avisos.push(`a peça "${r.codigo_peca}" não está no cadastro`);
        st.innerHTML = preenchidos.length
          ? `${okFoto} <strong>Leitura automática preencheu ${preenchidos.length} campo(s).</strong> Confira com a etiqueta antes de registrar.` +
            (avisos.length ? `<br><span style="color:var(--esmaltacao);font-weight:600">Atenção: ${G.esc(avisos.join(' e '))}.</span>` : '') +
            (r.observacao ? `<br><span class="muted">${G.esc(r.observacao)}</span>` : '')
          : `${okFoto} Confira os dados e registre.`;
      } catch (_) {
        if (path !== caminho) return;
        st.innerHTML = `${okFoto} Leitura automática indisponível agora — preencha à mão.`;
      }
    }

    bFoto.addEventListener('click', () => arquivo.click());
    arquivo.addEventListener('change', async () => {
      const file = arquivo.files && arquivo.files[0];
      if (!file) return;
      caminho = null;
      ia = null;
      enviando = true;
      mostrarErro('');
      // nova foto: apaga só o que a IA tinha posto e ninguém mexeu
      G.$$('.campo-ia', f).forEach((c) => { G.$('.input', c).value = ''; c.classList.remove('campo-ia'); });
      G.$('[data-previa]', app).innerHTML = `<img class="foto-prev" src="${URL.createObjectURL(file)}" alt="Foto da etiqueta">`;
      bFoto.textContent = 'Tirar outra foto';
      st.innerHTML = '<span class="carregando"></span> Enviando a foto…';
      try {
        if (!navigator.onLine) throw new Error(G.SEM_REDE);
        const blob = await G.reduzirImagem(file);
        const [a, m, dd] = G.hojeSP().split('-');
        const path = `${a}/${m}/${dd}/${crypto.randomUUID()}.jpg`;
        const { error } = await G.sb.storage.from('etiquetas').upload(path, blob, { contentType: 'image/jpeg', upsert: false });
        if (error) throw new Error(G.msgErro(error));
        caminho = path;
        enviando = false;
        arquivo.value = '';
        await lerComIA(path);
      } catch (e) {
        st.innerHTML = '';
        mostrarErro('A foto não foi enviada: ' + e.message);
      } finally {
        enviando = false;
        arquivo.value = '';
      }
    });
    const b = G.$('[data-registrar]', f);
    b.addEventListener('click', () => executar(b, async () => {
      if (enviando) throw new Error('Espere a foto terminar de enviar.');
      if (!caminho) throw new Error('Tire a foto da etiqueta azul primeiro.');
      const d = { cliente: exigir(val(f, 'cliente'), 'Cliente'), peca: exigir(val(f, 'codigo_peca').toUpperCase(), 'Cód. / Peça'), qtd: inteiro(val(f, 'quantidade')) };
      if (!(d.qtd > 0)) throw new Error('Informe a quantidade (número maior que zero).');
      const r = await G.rpc('gaiola_esmaltacao_registrar_externa', {
        p_token: G.token(), p_cliente: d.cliente, p_codigo_peca: d.peca, p_quantidade: d.qtd, p_foto_etiqueta: caminho, p_ia_leitura: ia,   // guarda o que a IA leu, para comparar com o que foi confirmado
      });
      return { ...d, ...r };
    }, (r) => ({ titulo: 'Etiqueta azul registrada', texto: 'Já está em esmaltação e aparece para a Expedição.', lote: { codigo_peca: r.peca, cliente: r.cliente, codigo: r.codigo, origem: 'externa', data_apontamento: G.hojeSP() }, detalhes: [['Quantidade', G.fmtNum(r.qtd)]] })));
  }

  // ---------------- EXPEDIÇÃO: receber e registrar ----------------
  // Expedição (computador, sem leitura de nada). Pedido de 07/12/2026: "Quantidade prevista" e,
  // ao lado, "Quantidade real" para digitar. Não precisa dizer se faltou ou sobrou: menos que o
  // previsto vira falta (Retrabalho justifica); mais corrige a quantidade do lote e registra erro de
  // apontamento de quem apontou (sql/expedicao_amais_corrige.sql). Etiqueta errada e
  // observação continuam opcionais. Banco: gaiola_expedicao_confirmar (sql/retrabalho.sql).
  async function telaExpedicao(c) {
    try { await carregarCadastros(); } catch (_) {}   // listas de cliente/peça (só para corrigir etiqueta)
    montarAcao(c, c.gaiola || c.codigo, c.status, `
      <div class="card pilha" data-form>
        <dl class="dados exp-dados">
          <dt>Cliente</dt><dd>${G.esc(c.cliente)}</dd>
          <dt>Peça</dt><dd>${G.esc(c.codigo_peca)}</dd>
          <dt>Esmaltação</dt><dd>${G.esc(c.esmaltacao_por || '—')}${c.esmaltacao_em ? ' · ' + G.fmtDataHora(c.esmaltacao_em) : ''}</dd>
        </dl>
        <div class="exp-qtds">
          <div class="exp-prevista"><span>Quantidade prevista</span><b>${G.fmtNum(c.quantidade)}</b></div>
          <label class="exp-real"><span>Quantidade real</span>
            <input class="input input-grande num" data-f="real" inputmode="numeric" pattern="[0-9]*" placeholder="Digite" autocomplete="off"></label>
        </div>
        <div class="resultado oculto" data-resultado></div>

        <details class="exp-mais" data-etiqueta-box>
          <summary>A etiqueta estava errada? (cliente ou código)</summary>
          <div class="pilha" style="margin-top:10px">
            <div class="aviso atencao">Corrija abaixo. Fica registrado como erro de etiqueta.</div>
            ${campo({ k: 'cliente', rotulo: 'Cliente certo', valor: c.cliente, lista: 'dl-cli' })}
            ${campo({ k: 'codigo_peca', rotulo: 'Cód. / Peça certo', valor: c.codigo_peca, lista: 'dl-pec', max: 60 })}
          </div>
        </details>
        <label class="campo"><span>Observação (opcional)</span><input class="input" data-f="obs" maxlength="300" placeholder="Ex.: faltou uma camada da gaiola"></label>
        <button class="btn btn-grande btn-confirma" data-enviar>Registrar</button>
      </div>`);
    const f = G.$('[data-form]', app);
    const inR = G.$('[data-f="real"]', f);
    const res = G.$('[data-resultado]', f), be = G.$('[data-enviar]', f);
    setTimeout(() => inR.focus(), 100);

    const sucesso = (r) => {
      const det = [['Chegou', G.fmtNum(r.recebido) + ' pç'], ['Previsto', G.fmtNum(c.quantidade) + ' pç']];
      if (c.origem === 'interna' && c.gaiola) det.push(['Gaiola livre', `${G.nomeGaiola(c.gaiola)} já pode ser usada`]);
      if (r.falta > 0) {
        // o banco já abateu o saldo do retrabalho apontado hoje (sql/retrabalho_saldo.sql)
        const dr = r.do_retrabalho || 0, rest = r.falta_restante ?? r.falta;
        if (dr) det.push(['Do retrabalho', G.fmtNum(dr) + ' pç']);
        if (r.status === 'encerrada') {
          return { titulo: 'Falta coberta pelo retrabalho', texto: `Faltaram ${G.fmtNum(r.falta)} peças, todas já apontadas no retrabalho. Lote encerrado.`, lote: c, detalhes: det };
        }
        return { tipo: 'atencao', titulo: `Ainda faltam ${G.fmtNum(rest)} peças`,
          texto: dr ? `Faltaram ${G.fmtNum(r.falta)} peças. ${G.fmtNum(dr)} já estavam no retrabalho. Ainda faltam ${G.fmtNum(rest)} — o Retrabalho vai justificar.`
            : `Faltaram ${G.fmtNum(r.falta)} peças — o Retrabalho vai justificar.`, lote: c, detalhes: det };
      }
      if (r.excesso > 0) {
        return { titulo: `Registrado: ${G.fmtNum(r.excesso)} peças a mais`, texto: `Quantidade do lote corrigida para ${G.fmtNum(r.recebido)}. Ficou registrado erro de apontamento da ${c.origem === 'externa' ? 'Esmaltação' : 'Produção'}. O lote foi encerrado.`, lote: c, detalhes: det };
      }
      return { titulo: 'Confirmado — lote encerrado', texto: 'Chegou tudo o que foi apontado.', lote: c, detalhes: det };
    };

    // Resultado ao vivo: falta / a mais / confere (o botão também diz o que vai acontecer)
    function calcular() {
      const n = inteiro(inR.value);
      res.classList.toggle('oculto', !inR.value.trim());
      if (!inR.value.trim()) { be.textContent = 'Registrar'; return; }
      if (!(n >= 0)) { res.className = 'resultado falta'; res.textContent = 'Digite só números.'; be.textContent = 'Registrar'; return; }
      const dif = n - c.quantidade;
      if (dif < 0) {
        res.className = 'resultado falta';
        res.innerHTML = `Faltam ${G.fmtNum(-dif)} peças<small>Vai para o Retrabalho justificar</small>`;
        be.textContent = `Registrar ${G.fmtNum(n)} — faltam ${G.fmtNum(-dif)}`;
      } else if (dif > 0) {
        res.className = 'resultado mais';
        res.innerHTML = `${G.fmtNum(dif)} peças a mais<small>A quantidade do lote vira ${G.fmtNum(n)} e fica registrado erro de apontamento da ${c.origem === 'externa' ? 'Esmaltação' : 'Produção'}</small>`;
        be.textContent = `Registrar ${G.fmtNum(n)} — ${G.fmtNum(dif)} a mais`;
      } else {
        res.className = 'resultado ok';
        res.innerHTML = 'Confere com o previsto ✓<small>O lote encerra</small>';
        be.textContent = `Registrar ${G.fmtNum(n)} — tudo certo`;
      }
    }
    inR.addEventListener('input', calcular);
    inR.addEventListener('keydown', (e) => { if (e.key === 'Enter') be.click(); });
    ligarClientePeca(G.$('[data-etiqueta-box]', f));

    be.addEventListener('click', () => executar(be, () => {
      if (!inR.value.trim()) throw new Error('Digite a quantidade real que chegou.');
      const n = inteiro(inR.value);
      if (!(n >= 0)) throw new Error('Quantidade real: digite só números.');
      const corrigir = G.$('[data-etiqueta-box]', f).open;
      const cliente = corrigir ? exigir(val(f, 'cliente'), 'Cliente certo') : '';
      const peca = corrigir ? exigir(val(f, 'codigo_peca'), 'Cód. / Peça certo').toUpperCase() : '';
      const mudouEtiqueta = corrigir && (cliente !== c.cliente || peca !== String(c.codigo_peca).toUpperCase());
      return G.rpc('gaiola_expedicao_confirmar', {
        p_token: G.token(), p_ciclo: c.id, p_recebido: n,
        p_cliente: mudouEtiqueta ? cliente : null, p_codigo_peca: mudouEtiqueta ? peca : null, p_obs: val(f, 'obs') || null,
      });
    }, sucesso));
  }

  // Pareamento vindo do app de alarme: #vincular=<token>&setor=…&apelido=…
  (() => {
    const h = new URLSearchParams(location.hash.slice(1));
    const tk = h.get('vincular');
    if (!tk) return;
    history.replaceState(null, '', location.pathname + location.search);   // tira o token do endereço
    if (!/^[0-9a-f]{40,80}$/i.test(tk)) return;
    const setor = ['producao', 'esmaltacao', 'expedicao', 'retrabalho'].includes(h.get('setor')) ? h.get('setor') : 'producao';
    C.vincular = { token: tk, setor, apelido: (h.get('apelido') || 'Aparelho').slice(0, 60) };
  })();
  // Gaiola aberta POR FORA do app (tag NFC encostada com o app fechado, ou QR lido pela
  // câmera do celular): conta como lida na mão e já abre a etapa (decidido em 04/12).
  // Só vale para a abertura da página; tocar na lista ou digitar o número continua não valendo.
  (() => {
    const p = params();
    const cod = p.get('g') ? G.codigoGaiola(p.get('g')) : null;
    if (cod && !p.get('alarme')) C.leitura = { codigo: cod, via: 'link', serial: '', em: Date.now() };
  })();
  rota();
})();

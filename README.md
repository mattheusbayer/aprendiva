# Aprendiva — Plataforma de cursos do Matheus Bayer (MVP)

> **Aprendiva — aprenda com quem ensina de verdade.**
> Vitrine de cursos de tecnologia, robótica, programação e IA, feita por professor,
> para professor e aluno. Por Matheus Bayer (Ibaiti-PR).

MVP em **arquivo único** (`index.html`, HTML/CSS/JS puro, sem biblioteca externa,
fontes do sistema, responsivo para celular/tablet/computador, botões ≥ 48px).
Não publicado ainda — abrir o arquivo no navegador já funciona em modo demonstração.

## Modelo (honesto, sem letra miúda)

- **Cadastro grátis** para vender, **sem mensalidade e sem taxa fixa por venda**.
- **Comissão de lançamento: 8%** sobre o preço bruto de cada venda originada na
  plataforma. **Trava de 12 meses real, por vendedor:** no cadastro, o percentual
  vigente é gravado em `plat_perfis.comissao_percentual_travada` +
  `comissao_travada_ate` (cadastro + 12 meses, com registro de aceite dos termos)
  e a RPC de venda usa esse percentual enquanto a trava vigorar; depois vale
  `plat_config.comissao_percentual` vigente (aviso de 30 dias, só vendas novas).
  Vendedor comum não altera a própria trava (trigger). No front demo, a constante
  é `COMISSAO_PERCENTUAL = 8`; logado, a calculadora usa o percentual travado do perfil.
- **Pagamento direto ao vendedor** nesta fase (link de pagamento ou WhatsApp dele).
  A plataforma **não segura dinheiro** e o **split automático ainda não está ligado**.
- **Interesse/pedido não é venda** e não gera comissão. Comissão só sobre venda
  declarada e confirmada, cobrada por **Pix no fechamento mensal depois da
  liquidação e dos 7 dias de arrependimento** (relatório do dia 1º só com vendas
  já elegíveis, pagamento até o dia 7; venda do fim do mês entra no seguinte).
  A RPC de status barra confirmar antes do prazo.
- **Reembolso em até 7 dias** devolve o valor ao aluno e **estorna a comissão**
  proporcionalmente. Taxa do gateway é à parte, do link/checkout do vendedor,
  sempre exibida na calculadora. **Sem garantia de vendas.**

## O que o MVP faz

1. **Home/catálogo** com busca, filtro por categoria e cards (capa em gradiente +
   emoji, cor escolhida ou imagem por URL https), detalhe do curso em modal,
   preço, vendedor e botão Comprar.
2. **Vitrine inicial com produtos reais do Matheus** (marcados “⭐ Do Matheus”):
   10 Projetos de Robótica (R$ 47), IA na Sala de Aula sem Bagunça (R$ 24,90),
   Missão Criptografia (R$ 24,90), livros de colorir Escola de Magia / Robôs Fofos /
   Animais Fofos (R$ 19,90 cada), Planilha Financeira do Autônomo (R$ 19,90) e
   Preço Certo do Freelancer (R$ 19,90). Links de pagamento só onde já existiam no
   workspace (página de links: Robótica + 3 livros); os demais levam ao WhatsApp
   (43) 99824-5660 — nenhum link foi inventado.
3. **Cadastro de vendedor + curso** validado (título, descrição, preço, categoria,
   capa cor/emoji/URL, link de pagamento https do vendedor, WhatsApp), **prévia ao
   vivo**, **calculadora de comissão transparente** (preço, taxa de gateway
   editável/simulada por meio de pagamento, comissão de 8%, líquido e comparativo
   com a referência Hotmart 9,9% + R$ 2,49 — ajuda oficial conferida em
   26/12/2026, com veredito honesto na tela: no Pix tende a ganhar, **no cartão
   pode perder**, e os serviços não são idênticos nesta fase) e aceite dos Termos
   do Vendedor + aviso de privacidade. Salva em `localStorage` (modo demo) e tenta
   gravar em `plat_cursos` se houver login de verdade e tabelas ativas. Curso novo
   entra **pendente e fora do catálogo público** (visível só no painel do vendedor
   e na fila do dono, compra desabilitada) até ser aprovado.
4. **Compra** (só curso aprovado): com consentimento LGPD, registra
   interesse/pedido local e tenta `plat_pedidos` via REST
   (`Prefer: return=minimal`) quando o curso é remoto (uuid); abre o link de
   pagamento do vendedor ou o WhatsApp dele, com os avisos honestos do modelo.
5. **Painéis conectados ao Supabase quando logado + tabelas ativas**: vendedor vê
   cursos/interesses/vendas próprias (`plat_cursos`/`plat_pedidos`/`plat_vendas`)
   e **declara venda via RPC `plat_registrar_venda`**; dono/admin vê pendentes
   remotos (aprova/oculta via PATCH), vendas + `plat_resumo_dono()` e muda status
   via RPC `plat_atualizar_status_venda`. Interesse, venda declarada e comissão a
   receber são seções/totais separados. **Sem login/tabelas, tudo segue demo local
   rotulado** (venda simulada declarada a partir do interesse, mesma trava de 7
   dias). **Área do aluno** segue local (interesses deste navegador + contato).
6. **Login** preparado para Supabase Auth por e-mail/senha via REST
   (`/auth/v1/token`, `/auth/v1/signup` com nome/tipo no metadata), com **fallback
   demo local sem senha guardada**. Se Auth/tabelas não responderem, aparece o
   banner **“Modo demonstração local — tabelas ainda não ativadas”**.
7. **Termos de uso, Termos do Vendedor, privacidade/LGPD** (dados, finalidade,
   compartilhamento com o vendedor escolhido, retenção, direitos e contato do
   titular: WhatsApp (43) 99824-5660 / matheusbayer04@gmail.com), **reembolso e
   suporte**, em seção própria; avisos curtos + consentimento nos formulários de
   curso, conta e compra.
8. Escape de HTML em tudo que o usuário digita e validação de URL **https**.

## Supabase

- Projeto existente do Arcade: `https://zqmrsxzvzehkrihfkyxg.supabase.co`
- Chave anon pública (a mesma do Arcade; quem protege é o RLS) já embutida no front.
  **Nunca** colocar `service_role` no front.
- Contrato completo em `backend-README.md`; schema idempotente em
  `supabase-schema.sql` (tabelas `plat_*`, RLS, moderação, RPC de venda/comissão).
- Para ativar de verdade: rodar o SQL no SQL Editor → ativar Auth por e-mail →
  criar a conta do Matheus pelo site → promover a `admin` (SQL no backend-README)
  → rodar o seed comentado. Atenção: o schema é idempotente e **não reseta** uma
  comissão já gravada; se uma instalação antiga tiver 10% em `plat_config`, ajustar
  com `update public.plat_config set comissao_percentual = 8.00 where id = 1;`
- Limites conhecidos: e-mail do Supabase gratuito tem teto baixo de envios/hora
  (configurar SMTP próprio para uso real); projeto gratuito pausa após inatividade.

## Arquivos desta pasta

| Arquivo | O quê |
|---|---|
| `index.html` | Front-end completo do MVP (arquivo único) |
| `README.md` | Este documento |
| `identidade-e-modelo.md` | Nome, slogan, identidade visual e modelo de comissão |
| `pesquisa-regras.md` | Regras, split, LGPD e caminho seguro (PF sem CNPJ) |
| `backend-README.md` | Contrato REST/RLS do back-end |
| `supabase-schema.sql` | Schema idempotente das tabelas `plat_*` |
| `qa-supervisor.md` | QA independente: veredito, testes, correções e ressalvas |

## Limitações do MVP (ditas na cara)

- Sem checkout próprio, entrega de conteúdo ou área de membros: compra, acesso e
  suporte são entre aluno e vendedor (link/WhatsApp).
- Pedido registrado é **interesse/clique**, não prova de pagamento; comissão no
  modelo Pix depende de declaração do vendedor + cobrança manual. Garantia de
  verdade só com split automático (gateway a confirmar, ver `pesquisa-regras.md`).
- Painéis só são reais com login + tabelas ativas (e dono remoto só para conta
  `admin`); sem isso são **demo local rotulado**. Nada aqui finge venda real.
  RLS/RPCs ainda precisam do checklist do `backend-README.md` §7 com contas reais
  depois de rodar o SQL — nada foi executado/publicado nesta rodada.
- Nome “Aprendiva” ainda precisa de checagem de domínio (registro.br), marca
  (INPI, classe 41) e handles antes de divulgar — disponibilidade não prometida.
- Termos devem ser revisados por advogado/contador antes de cobrar de terceiros.

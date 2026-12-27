-- ============================================================================
-- PLATAFORMA DE CURSOS (MVP tipo Hotmart/vitrine) — SCHEMA SUPABASE
-- Projeto existente: arcade-retro
-- URL: https://zqmrsxzvzehkrihfkyxg.supabase.co
--
-- COMO USAR
--   1. Abra o Supabase > SQL Editor > New query.
--   2. Cole este arquivo INTEIRO e clique em Run.
--   3. Depois siga o backend-README.md (ativar Auth, criar a conta do
--      Matheus, promover a admin e só então rodar o seed comentado no fim).
--
-- SEGURANÇA / CONVIVÊNCIA COM O ARCADE
--   * Todas as tabelas têm prefixo plat_ — nada aqui toca em public.pontuacoes.
--   * RLS habilitado em tudo + GRANTs explícitos (policy sem grant =
--     "permission denied", lição aprendida no Arcade).
--   * A chave anon é pública por desenho; quem protege é o RLS.
--     NUNCA coloque a chave service_role no front-end.
--   * Script idempotente: pode rodar de novo sem duplicar tabelas/policies
--     e sem resetar a comissão já configurada em plat_config.
--   * Moderação: curso novo nasce 'pendente' e só o admin aprova.
--     Vendedor não consegue se auto-aprovar nem se promover a admin
--     (triggers abaixo, mesmo chamando a API REST na mão).
--   * Comissão da plataforma: plat_config.comissao_percentual (padrão 8% no lançamento).
--     TRAVA DE 12 MESES (real, por vendedor): no cadastro, o percentual vigente
--     é gravado em plat_perfis.comissao_percentual_travada com
--     comissao_travada_ate = cadastro + 12 meses, e a RPC de venda usa esse
--     percentual enquanto a trava estiver vigente. Depois do prazo vale a
--     config vigente. Vendedor comum NÃO altera esses campos (trigger).
--     Cada venda guarda um snapshot do percentual aplicado, então mudar a
--     config NÃO altera vendas antigas.
--   * Comissão só é cobrada após liquidação + 7 dias de arrependimento:
--     venda nasce 'registrada' e a RPC de status barra confirmar
--     (registrada -> comissao_pendente) antes de criado_em + 7 dias.
-- ============================================================================

begin;

create extension if not exists pgcrypto;

-- ============================================================================
-- 1. TABELAS
-- ============================================================================

-- Perfis: 1 linha por usuário do Supabase Auth (criada por trigger no signup).
-- tipo  = papel de negócio (vendedor/aluno)
-- papel = papel de sistema (usuario/admin) — admin é o dono (Matheus).
create table if not exists public.plat_perfis (
  id            uuid primary key references auth.users (id) on delete cascade,
  nome          text not null
                  check (char_length(btrim(nome)) between 2 and 120),
  email         text not null
                  check (char_length(email) <= 254
                         and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  whatsapp      text
                  check (whatsapp is null or whatsapp ~ '^[0-9]{10,15}$'),
  tipo          text not null default 'aluno'
                  check (tipo in ('vendedor', 'aluno')),
  papel         text not null default 'usuario'
                  check (papel in ('usuario', 'admin')),
  -- Trava de comissão por 12 meses + registro de aceite dos termos.
  comissao_percentual_travada numeric(5,2)
                  check (comissao_percentual_travada is null
                         or (comissao_percentual_travada >= 0
                             and comissao_percentual_travada <= 50)),
  comissao_travada_ate timestamptz,
  termos_aceitos_em timestamptz,
  termos_versao text
                  check (termos_versao is null
                         or char_length(btrim(termos_versao)) between 1 and 40),
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
comment on table public.plat_perfis is
  'Perfil da plataforma ligado ao auth.users. whatsapp = só dígitos com DDI (ex.: 5543999999999). papel=admin é o dono da plataforma. comissao_percentual_travada/comissao_travada_ate = trava de 12 meses do percentual vigente na entrada; vendedor comum não altera.';
create unique index if not exists plat_perfis_email_unico
  on public.plat_perfis (lower(email));

-- Configuração global (linha única id=1). Hoje: percentual de comissão.
create table if not exists public.plat_config (
  id                   smallint primary key check (id = 1),
  comissao_percentual  numeric(5,2) not null default 8.00
                         check (comissao_percentual >= 0
                                and comissao_percentual <= 50),
  atualizado_em        timestamptz not null default now(),
  atualizado_por       uuid references public.plat_perfis (id)
                         on delete set null
);
comment on table public.plat_config is
  'Configuração da plataforma (linha única). comissao_percentual padrão 8% (lançamento) — só o admin altera; vale só para vendas futuras.';
insert into public.plat_config (id, comissao_percentual)
values (1, 8.00)
on conflict (id) do nothing;

-- Trava de 12 meses em instalação que já existia sem as colunas (idempotente).
alter table public.plat_perfis
  add column if not exists comissao_percentual_travada numeric(5,2)
    check (comissao_percentual_travada is null
           or (comissao_percentual_travada >= 0
               and comissao_percentual_travada <= 50)),
  add column if not exists comissao_travada_ate timestamptz,
  add column if not exists termos_aceitos_em timestamptz,
  add column if not exists termos_versao text
    check (termos_versao is null
           or char_length(btrim(termos_versao)) between 1 and 40);
-- Backfill só de quem ainda não tem trava: percentual vigente da config,
-- prazo contado da criação do perfil. Rodar de novo não mexe em trava gravada.
update public.plat_perfis p
   set comissao_percentual_travada =
         coalesce((select c.comissao_percentual from public.plat_config c where c.id = 1), 8.00),
       comissao_travada_ate = p.criado_em + interval '12 months'
 where p.comissao_percentual_travada is null;

-- Cursos da vitrine. Pagamento/entrega são do vendedor (link externo/WhatsApp)
-- nesta fase; a plataforma registra interesse (plat_pedidos) e a venda
-- declarada/confirmada (plat_vendas) para cobrar a comissão.
create table if not exists public.plat_cursos (
  id                uuid primary key default gen_random_uuid(),
  vendedor_id       uuid not null
                      references public.plat_perfis (id) on delete cascade,
  titulo            text not null
                      check (char_length(btrim(titulo)) between 3 and 120),
  descricao         text not null
                      check (char_length(btrim(descricao)) between 10 and 2000),
  preco             numeric(10,2) not null default 0
                      check (preco >= 0 and preco <= 10000),
  categoria         text not null default 'Outros'
                      check (char_length(btrim(categoria)) between 2 and 40),
  capa_cor          text not null default '#8B5CFF'
                      check (capa_cor ~ '^#[0-9A-Fa-f]{6}$'),
  capa_emoji        text not null default '🎓'
                      check (char_length(capa_emoji) between 1 and 8),
  capa_url          text
                      check (capa_url is null
                             or (capa_url ~ '^https://[^[:space:]]+$'
                                 and char_length(capa_url) <= 500)),
  link_pagamento    text
                      check (link_pagamento is null
                             or (link_pagamento ~ '^https://[^[:space:]]+$'
                                 and char_length(link_pagamento) <= 500)),
  contato_whatsapp  text
                      check (contato_whatsapp is null
                             or contato_whatsapp ~ '^[0-9]{10,15}$'),
  status            text not null default 'pendente'
                      check (status in ('aprovado', 'pendente', 'oculto')),
  aprovado_em       timestamptz,
  criado_em         timestamptz not null default now(),
  atualizado_em     timestamptz not null default now(),
  -- Sem link de pagamento E sem WhatsApp o aluno não tem como comprar.
  check (link_pagamento is not null or contato_whatsapp is not null)
);
comment on table public.plat_cursos is
  'Cursos da vitrine. Nasce pendente (moderação). preco em R$, teto R$ 10.000 no MVP. link_pagamento só https.';
-- Necessário para a FK composta de plat_vendas (garante vendedor = dono do curso).
create unique index if not exists plat_cursos_id_vendedor_unico
  on public.plat_cursos (id, vendedor_id);
create index if not exists plat_cursos_catalogo_idx
  on public.plat_cursos (status, criado_em desc);
create index if not exists plat_cursos_vendedor_idx
  on public.plat_cursos (vendedor_id, criado_em desc);
create index if not exists plat_cursos_categoria_idx
  on public.plat_cursos (categoria) where status = 'aprovado';

-- Pedidos = registro de interesse/clique (NÃO é venda nem pagamento).
-- anon insere, mas não lê. Vendedor lê os dos próprios cursos; admin lê tudo.
create table if not exists public.plat_pedidos (
  id                uuid primary key default gen_random_uuid(),
  curso_id          uuid not null
                      references public.plat_cursos (id) on delete cascade,
  comprador_nome    text not null
                      check (char_length(btrim(comprador_nome)) between 2 and 120),
  comprador_email   text not null
                      check (char_length(comprador_email) <= 254
                             and comprador_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  comprador_whatsapp text
                      check (comprador_whatsapp is null
                             or comprador_whatsapp ~ '^[0-9]{10,15}$'),
  status            text not null default 'interesse'
                      check (status in ('interesse', 'clicou_pagamento')),
  criado_em         timestamptz not null default now()
);
comment on table public.plat_pedidos is
  'Interesse/clique de compra. Não prova pagamento. anon insere e não lê; vendedor lê os dos próprios cursos.';
create index if not exists plat_pedidos_curso_idx
  on public.plat_pedidos (curso_id, criado_em desc);
create index if not exists plat_pedidos_email_idx
  on public.plat_pedidos (lower(comprador_email), criado_em desc);

-- Vendas = ledger da comissão do dono.
--   registrada         -> venda declarada, aguardando conferência/liquidação
--                         e os 7 dias de arrependimento (NÃO é comissão a receber)
--   comissao_pendente  -> admin confirmou após o prazo; comissão a receber
--   comissao_paga      -> comissão recebida (Pix) ou retida no split
--   reembolsada        -> venda desfeita; comissão não é devida
-- metodo split_automatico só entra via webhook de gateway (Edge Function
-- com service_role no servidor) ou lançamento manual do admin.
-- NINGUÉM insere direto nesta tabela pelo front (sem grant de INSERT):
-- a entrada é pela RPC plat_registrar_venda, que calcula os valores.
create table if not exists public.plat_vendas (
  id                   uuid primary key default gen_random_uuid(),
  curso_id             uuid not null,
  vendedor_id          uuid not null,
  pedido_id            uuid references public.plat_pedidos (id)
                         on delete set null,
  comprador_nome       text not null
                         check (char_length(btrim(comprador_nome)) between 2 and 120),
  comprador_email      text not null
                         check (char_length(comprador_email) <= 254
                                and comprador_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  comprador_whatsapp   text
                         check (comprador_whatsapp is null
                                or comprador_whatsapp ~ '^[0-9]{10,15}$'),
  preco                numeric(10,2) not null
                         check (preco > 0 and preco <= 10000),
  taxa_gateway         numeric(10,2) not null default 0
                         check (taxa_gateway >= 0 and taxa_gateway <= preco),
  comissao_percentual  numeric(5,2) not null
                         check (comissao_percentual >= 0
                                and comissao_percentual <= 50),
  comissao_valor       numeric(10,2) not null check (comissao_valor >= 0),
  liquido_vendedor     numeric(10,2) not null check (liquido_vendedor >= 0),
  status               text not null default 'registrada'
                         check (status in ('registrada', 'comissao_pendente',
                                           'comissao_paga', 'reembolsada')),
  metodo               text not null default 'cobranca_pix'
                         check (metodo in ('split_automatico', 'cobranca_pix')),
  gateway_ref          text
                         check (gateway_ref is null
                                or char_length(btrim(gateway_ref)) between 1 and 120),
  criado_em            timestamptz not null default now(),
  pago_em              timestamptz,
  atualizado_em        timestamptz not null default now(),
  -- FK composta: o vendedor da venda TEM que ser o dono do curso.
  foreign key (curso_id, vendedor_id)
    references public.plat_cursos (id, vendedor_id) on delete cascade,
  -- A conta fecha sempre, sem depender do front:
  --   comissão = round(preço × percentual / 100, 2)  (sobre o bruto)
  --   líquido  = preço − taxa do gateway − comissão
  check (comissao_valor = round(preco * comissao_percentual / 100, 2)),
  check (liquido_vendedor = preco - taxa_gateway - comissao_valor),
  check (status <> 'comissao_paga' or pago_em is not null)
);
comment on table public.plat_vendas is
  'Ledger de vendas/comissão. Inserção só via RPC plat_registrar_venda ou webhook server-side. Vendedor lê só as próprias; admin lê tudo; anon não lê nem insere.';
create unique index if not exists plat_vendas_gateway_ref_unico
  on public.plat_vendas (gateway_ref) where gateway_ref is not null;
-- Um pedido (clique) vira no máximo uma venda: declarar a mesma venda duas
-- vezes com o mesmo pedido_id é barrado pelo banco.
create unique index if not exists plat_vendas_pedido_unico
  on public.plat_vendas (pedido_id) where pedido_id is not null;
create index if not exists plat_vendas_vendedor_idx
  on public.plat_vendas (vendedor_id, criado_em desc);
create index if not exists plat_vendas_status_idx
  on public.plat_vendas (status, criado_em desc);
create index if not exists plat_vendas_curso_idx
  on public.plat_vendas (curso_id, criado_em desc);

-- Catálogo público: só cursos aprovados + nome do vendedor, sem expor
-- e-mail/whatsapp do perfil. View do dono (postgres) de propósito: o filtro
-- status='aprovado' é a barreira, e as colunas são só as públicas.
create or replace view public.plat_catalogo as
select c.id, c.vendedor_id, p.nome as vendedor_nome, c.titulo, c.descricao,
       c.preco, c.categoria, c.capa_cor, c.capa_emoji, c.capa_url,
       c.link_pagamento, c.contato_whatsapp, c.status, c.criado_em
from public.plat_cursos c
join public.plat_perfis p on p.id = c.vendedor_id
where c.status = 'aprovado';
comment on view public.plat_catalogo is
  'Catálogo público (só aprovados). O front lê daqui sem login.';

-- ============================================================================
-- 2. FUNÇÕES E TRIGGERS
-- ============================================================================

-- É admin? SECURITY DEFINER para não recursar no RLS de plat_perfis.
-- Só revela o próprio status de admin de quem chama.
create or replace function public.plat_is_admin()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return exists (
    select 1 from public.plat_perfis
    where id = auth.uid() and papel = 'admin'
  );
end;
$$;

create or replace function public.plat_set_atualizado_em()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.atualizado_em := now();
  return new;
end;
$$;

create or replace function public.plat_config_atualizado()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.atualizado_em := now();
  if auth.uid() is not null then
    new.atualizado_por := auth.uid();
  end if;
  return new;
end;
$$;

-- Ninguém se promove a admin pelo front/API. Só SQL Editor (auth.uid() nulo)
-- ou um admin existente mudam papel.
create or replace function public.plat_proteger_perfil()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is not null and not public.plat_is_admin() then
    -- E-mail do perfil tem que ser o e-mail real da conta Auth (impede
    -- trocar pelo e-mail do dono e ser promovido a admin por engano).
    if lower(new.email) is distinct from
       (select lower(u.email) from auth.users u where u.id = new.id) then
      raise exception 'e-mail do perfil deve ser o e-mail da conta'
        using errcode = '42501';
    end if;
    if tg_op = 'INSERT' and new.papel <> 'usuario' then
      raise exception 'papel admin só pode ser concedido pelo dono da plataforma'
        using errcode = '42501';
    end if;
    if tg_op = 'INSERT' then
      -- Perfil criado pela API (fora do trigger de signup): a trava nasce do
      -- percentual vigente, nunca do valor que o usuário mandar.
      select comissao_percentual into new.comissao_percentual_travada
        from public.plat_config where id = 1;
      new.comissao_percentual_travada :=
        coalesce(new.comissao_percentual_travada, 8.00);
      new.comissao_travada_ate := now() + interval '12 months';
      new.termos_aceitos_em := null;
      new.termos_versao := null;
    end if;
    if tg_op = 'UPDATE' then
      if new.papel <> old.papel then
        raise exception 'papel admin só pode ser concedido pelo dono da plataforma'
          using errcode = '42501';
      end if;
      if new.id <> old.id then
        raise exception 'id do perfil não pode ser alterado'
          using errcode = '42501';
      end if;
      -- Trava/aceite são registro da plataforma: vendedor comum não muda
      -- (nem para baixar a própria comissão, nem para esticar o prazo).
      new.comissao_percentual_travada := old.comissao_percentual_travada;
      new.comissao_travada_ate := old.comissao_travada_ate;
      new.termos_aceitos_em := old.termos_aceitos_em;
      new.termos_versao := old.termos_versao;
    end if;
  end if;
  return new;
end;
$$;

-- Moderação: vendedor não se auto-aprova; editar conteúdo de curso aprovado
-- volta para 'pendente'; pausar (oculto) e despausar curso já aprovado pode.
create or replace function public.plat_moderar_curso()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- SQL Editor / service_role (sem usuário) e admin: só carimba aprovação.
  if auth.uid() is null or public.plat_is_admin() then
    if new.status = 'aprovado'
       and (tg_op = 'INSERT' or old.status <> 'aprovado') then
      new.aprovado_em := now();
    end if;
    return new;
  end if;

  if tg_op = 'INSERT' then
    new.status := 'pendente';
    new.aprovado_em := null;
    return new;
  end if;

  -- UPDATE de vendedor comum:
  if new.vendedor_id <> old.vendedor_id then
    raise exception 'curso não pode mudar de dono' using errcode = '42501';
  end if;
  new.aprovado_em := old.aprovado_em;  -- não forja data de aprovação
  if (new.titulo, new.descricao, new.preco, new.categoria, new.capa_cor,
      new.capa_emoji, new.capa_url, new.link_pagamento, new.contato_whatsapp)
     is distinct from
     (old.titulo, old.descricao, old.preco, old.categoria, old.capa_cor,
      old.capa_emoji, old.capa_url, old.link_pagamento, old.contato_whatsapp)
     and (old.status = 'aprovado'
          or (old.status = 'oculto' and old.aprovado_em is not null)) then
    -- Mudou o conteúdo de curso já aprovado (inclusive pausado): revisa de
    -- novo E apaga o carimbo de aprovação. Sem apagar, o vendedor se
    -- re-aprovaria sozinho num UPDATE seguinte só de status (bypass de
    -- moderação encontrado na revisão QA de 26/12/2026).
    new.status := 'pendente';
    new.aprovado_em := null;
  elsif new.status = 'aprovado' and old.status <> 'aprovado'
        and old.aprovado_em is null then
    raise exception 'curso ainda não foi aprovado pelo dono da plataforma'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

-- Cria o perfil automaticamente no signup (nome/whatsapp/tipo vêm do
-- user_metadata que o front manda no signUp). Robusto: nunca quebra o cadastro.
create or replace function public.plat_handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_nome text;
  v_whatsapp text;
  v_tipo text;
begin
  if new.email is null then
    return new;  -- cadastro sem e-mail (ex.: telefone) não cria perfil
  end if;
  v_nome := left(coalesce(
    nullif(btrim(new.raw_user_meta_data ->> 'nome'), ''),
    split_part(coalesce(new.email, ''), '@', 1),
    'Usuário'), 120);
  if char_length(v_nome) < 2 then
    v_nome := v_nome || ' (aluno)';
  end if;
  v_whatsapp := regexp_replace(
    coalesce(new.raw_user_meta_data ->> 'whatsapp', ''), '\D', '', 'g');
  if v_whatsapp !~ '^[0-9]{10,15}$' then
    v_whatsapp := null;
  end if;
  v_tipo := case when new.raw_user_meta_data ->> 'tipo' = 'vendedor'
                 then 'vendedor' else 'aluno' end;
  -- Trava de 12 meses: percentual vigente no cadastro, registrado no perfil.
  -- Aceite dos termos: só carimba se o front mandar termos_aceitos='true'
  -- (checkbox de consentimento), guardando a versão aceita.
  insert into public.plat_perfis
    (id, nome, email, whatsapp, tipo, papel,
     comissao_percentual_travada, comissao_travada_ate,
     termos_aceitos_em, termos_versao)
  values (new.id, v_nome, new.email, v_whatsapp, v_tipo, 'usuario',
          coalesce((select c.comissao_percentual
                      from public.plat_config c where c.id = 1), 8.00),
          now() + interval '12 months',
          case when new.raw_user_meta_data ->> 'termos_aceitos' = 'true'
               then now() else null end,
          case when new.raw_user_meta_data ->> 'termos_aceitos' = 'true'
               then left(nullif(btrim(new.raw_user_meta_data ->> 'termos_versao'), ''), 40)
               else null end)
  on conflict do nothing;
  return new;
end;
$$;

-- ----------------------------------------------------------------------------
-- RPC: registrar venda (única porta de entrada pelo front)
--   * Vendedor logado declara venda do PRÓPRIO curso APROVADO (cobranca_pix):
--     preço é forçado = preço do curso, status 'registrada'.
--   * Admin lança qualquer venda de curso aprovado: cobranca_pix também
--     nasce 'registrada' (comissão só confirma após liquidação + 7 dias);
--     split_automatico -> 'comissao_paga' (comissão já retida no gateway;
--     split só entra com regra de liberação/estorno no mesmo prazo).
--   * Percentual: o travado no perfil do vendedor, se vigente; senão a config.
--   * anon não executa. Valores são calculados aqui, nunca vêm do front.
-- ----------------------------------------------------------------------------
create or replace function public.plat_registrar_venda(
  p_curso_id uuid,
  p_comprador_nome text,
  p_comprador_email text,
  p_comprador_whatsapp text default null,
  p_preco numeric default null,
  p_taxa_gateway numeric default 0,
  p_metodo text default 'cobranca_pix',
  p_gateway_ref text default null,
  p_pedido_id uuid default null
)
returns public.plat_vendas
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_admin boolean;
  v_curso public.plat_cursos%rowtype;
  v_preco numeric(10,2);
  v_taxa numeric(10,2) := coalesce(p_taxa_gateway, 0);
  v_percentual numeric(5,2);
  v_comissao numeric(10,2);
  v_status text;
  v_pago_em timestamptz;
  v_whatsapp text;
  v_venda public.plat_vendas%rowtype;
begin
  if v_uid is null then
    raise exception 'faça login para registrar uma venda' using errcode = '42501';
  end if;
  v_admin := public.plat_is_admin();

  select * into v_curso from public.plat_cursos where id = p_curso_id;
  if not found then
    raise exception 'curso não encontrado' using errcode = 'P0002';
  end if;
  if not v_admin and v_curso.vendedor_id <> v_uid then
    raise exception 'você só registra venda dos seus próprios cursos'
      using errcode = '42501';
  end if;
  if v_curso.status <> 'aprovado' then
    -- Curso pendente/oculto está fora do catálogo: não vende, não declara.
    raise exception 'curso ainda não aprovado não pode ter venda declarada'
      using errcode = '42501';
  end if;
  if p_metodo not in ('split_automatico', 'cobranca_pix') then
    raise exception 'método inválido' using errcode = '22023';
  end if;
  if p_pedido_id is not null and not exists (
       select 1 from public.plat_pedidos
       where id = p_pedido_id and curso_id = p_curso_id) then
    raise exception 'pedido não pertence a este curso' using errcode = '22023';
  end if;

  if v_admin then
    v_preco := coalesce(p_preco, v_curso.preco);
    if p_metodo = 'split_automatico' then
      v_status := 'comissao_paga';
      v_pago_em := now();
    else
      -- Mesmo lançamento do admin espera liquidação + 7 dias para confirmar.
      v_status := 'registrada';
      v_pago_em := null;
    end if;
  else
    -- Vendedor declarando: sem desconto inventado, sem split fingido.
    if p_metodo <> 'cobranca_pix' then
      raise exception 'vendedor só declara venda no modelo cobrança Pix'
        using errcode = '42501';
    end if;
    if p_preco is not null and p_preco <> v_curso.preco then
      raise exception 'preço da venda declarada deve ser o preço do curso (%)',
        v_curso.preco using errcode = '22023';
    end if;
    if p_gateway_ref is not null and btrim(p_gateway_ref) <> '' then
      -- gateway_ref é do split/webhook (admin/servidor). Vendedor não
      -- reserva referência alheia nem finge venda de gateway.
      raise exception 'gateway_ref só em venda de split lançada pelo dono'
        using errcode = '42501';
    end if;
    v_preco := v_curso.preco;
    if v_taxa < 0 or v_taxa > v_preco * 0.30 then
      raise exception 'taxa de gateway fora do razoável (máx. 30%% do preço)'
        using errcode = '22023';
    end if;
    v_status := 'registrada';
    v_pago_em := null;
  end if;

  if v_preco <= 0 then
    raise exception 'curso gratuito não gera venda/comissão'
      using errcode = '22023';
  end if;
  if v_taxa < 0 or v_taxa > v_preco then
    raise exception 'taxa de gateway deve ficar entre 0 e o preço'
      using errcode = '22023';
  end if;

  -- Trava de 12 meses do vendedor manda; vencida/ausente, vale a config.
  select comissao_percentual_travada into v_percentual
    from public.plat_perfis
   where id = v_curso.vendedor_id
     and comissao_percentual_travada is not null
     and comissao_travada_ate > now();
  if v_percentual is null then
    select comissao_percentual into v_percentual
    from public.plat_config where id = 1;
  end if;
  v_percentual := coalesce(v_percentual, 8.00);
  v_comissao := round(v_preco * v_percentual / 100, 2);

  v_whatsapp := regexp_replace(coalesce(p_comprador_whatsapp, ''), '\D', '', 'g');
  if v_whatsapp !~ '^[0-9]{10,15}$' then
    v_whatsapp := null;
  end if;

  insert into public.plat_vendas (
    curso_id, vendedor_id, pedido_id, comprador_nome, comprador_email,
    comprador_whatsapp, preco, taxa_gateway, comissao_percentual,
    comissao_valor, liquido_vendedor, status, metodo, gateway_ref, pago_em)
  values (
    v_curso.id, v_curso.vendedor_id, p_pedido_id,
    btrim(p_comprador_nome), lower(btrim(p_comprador_email)), v_whatsapp,
    v_preco, v_taxa, v_percentual, v_comissao,
    v_preco - v_taxa - v_comissao, v_status, p_metodo,
    nullif(btrim(coalesce(p_gateway_ref, '')), ''), v_pago_em)
  returning * into v_venda;
  return v_venda;
end;
$$;

-- RPC: admin muda o status da venda (conferiu / recebeu Pix / reembolsou).
-- Confirmar comissão (registrada -> comissao_pendente) só é permitido após
-- criado_em + 7 dias: é a trava de "liquidação + arrependimento" no banco,
-- não só no texto. Antes disso, a venda fica 'registrada' (previsão).
create or replace function public.plat_atualizar_status_venda(
  p_venda_id uuid,
  p_novo_status text
)
returns public.plat_vendas
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_venda public.plat_vendas%rowtype;
  v_ok boolean;
begin
  if not public.plat_is_admin() then
    raise exception 'só o dono da plataforma altera status de venda'
      using errcode = '42501';
  end if;
  select * into v_venda from public.plat_vendas where id = p_venda_id;
  if not found then
    raise exception 'venda não encontrada' using errcode = 'P0002';
  end if;
  v_ok := (v_venda.status, p_novo_status) in (
    ('registrada', 'comissao_pendente'),
    ('registrada', 'reembolsada'),
    ('comissao_pendente', 'comissao_paga'),
    ('comissao_pendente', 'reembolsada'),
    ('comissao_paga', 'reembolsada'));
  if not v_ok then
    raise exception 'transição inválida: % -> %', v_venda.status, p_novo_status
      using errcode = '22023';
  end if;
  if v_venda.status = 'registrada' and p_novo_status = 'comissao_pendente'
     and v_venda.criado_em > now() - interval '7 days' then
    raise exception 'comissão só pode ser confirmada após a liquidação e os 7 dias de arrependimento (a partir de %)',
      to_char(v_venda.criado_em + interval '7 days', 'DD/MM/YYYY')
      using errcode = '42501';
  end if;
  update public.plat_vendas
     set status = p_novo_status,
         pago_em = case when p_novo_status = 'comissao_paga'
                        then now() else pago_em end,
         atualizado_em = now()
   where id = p_venda_id
   returning * into v_venda;
  return v_venda;
end;
$$;

-- RPC: resumo do painel do dono (agregado por status, sem limite de 1000 linhas).
create or replace function public.plat_resumo_dono()
returns table (
  status text,
  vendas bigint,
  bruto numeric,
  comissao numeric,
  liquido_vendedores numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.plat_is_admin() then
    raise exception 'só o dono da plataforma vê o resumo' using errcode = '42501';
  end if;
  return query
    select v.status, count(*), coalesce(sum(v.preco), 0),
           coalesce(sum(v.comissao_valor), 0),
           coalesce(sum(v.liquido_vendedor), 0)
    from public.plat_vendas v
    group by v.status
    order by v.status;
end;
$$;

-- Triggers (recriados a cada execução do script).
drop trigger if exists plat_perfis_atualizado on public.plat_perfis;
create trigger plat_perfis_atualizado
  before update on public.plat_perfis
  for each row execute function public.plat_set_atualizado_em();

drop trigger if exists plat_perfis_proteger on public.plat_perfis;
create trigger plat_perfis_proteger
  before insert or update on public.plat_perfis
  for each row execute function public.plat_proteger_perfil();

drop trigger if exists plat_config_atualizado on public.plat_config;
create trigger plat_config_atualizado
  before update on public.plat_config
  for each row execute function public.plat_config_atualizado();

drop trigger if exists plat_cursos_atualizado on public.plat_cursos;
create trigger plat_cursos_atualizado
  before update on public.plat_cursos
  for each row execute function public.plat_set_atualizado_em();

drop trigger if exists plat_cursos_moderar on public.plat_cursos;
create trigger plat_cursos_moderar
  before insert or update on public.plat_cursos
  for each row execute function public.plat_moderar_curso();

drop trigger if exists plat_vendas_atualizado on public.plat_vendas;
create trigger plat_vendas_atualizado
  before update on public.plat_vendas
  for each row execute function public.plat_set_atualizado_em();

drop trigger if exists plat_on_auth_user_created on auth.users;
create trigger plat_on_auth_user_created
  after insert on auth.users
  for each row execute function public.plat_handle_new_user();

-- ============================================================================
-- 3. RLS + GRANTS  (os dois juntos, sempre)
-- ============================================================================

alter table public.plat_perfis  enable row level security;
alter table public.plat_config  enable row level security;
alter table public.plat_cursos  enable row level security;
alter table public.plat_pedidos enable row level security;
alter table public.plat_vendas  enable row level security;

-- Limpa qualquer grant padrão e concede só o necessário.
revoke all on public.plat_perfis, public.plat_config, public.plat_cursos,
              public.plat_pedidos, public.plat_vendas, public.plat_catalogo
  from public, anon, authenticated;

grant select, insert, update, delete on public.plat_perfis  to authenticated;
grant select on public.plat_config to anon, authenticated;
grant update on public.plat_config to authenticated;  -- policy: só admin
grant select on public.plat_cursos to anon, authenticated;
grant insert, update, delete on public.plat_cursos to authenticated;
grant insert on public.plat_pedidos to anon, authenticated;
grant select, update, delete on public.plat_pedidos to authenticated;
grant select on public.plat_vendas to authenticated;  -- escrita só via RPC
grant select on public.plat_catalogo to anon, authenticated;

revoke all on function public.plat_is_admin() from public;
grant execute on function public.plat_is_admin() to anon, authenticated;
revoke all on function public.plat_registrar_venda(uuid, text, text, text, numeric, numeric, text, text, uuid) from public, anon;
grant execute on function public.plat_registrar_venda(uuid, text, text, text, numeric, numeric, text, text, uuid) to authenticated;
revoke all on function public.plat_atualizar_status_venda(uuid, text) from public, anon;
grant execute on function public.plat_atualizar_status_venda(uuid, text) to authenticated;
revoke all on function public.plat_resumo_dono() from public, anon;
grant execute on function public.plat_resumo_dono() to authenticated;
revoke all on function public.plat_handle_new_user() from public, anon, authenticated;
revoke all on function public.plat_proteger_perfil() from public, anon, authenticated;
revoke all on function public.plat_moderar_curso() from public, anon, authenticated;
revoke all on function public.plat_set_atualizado_em() from public, anon, authenticated;
revoke all on function public.plat_config_atualizado() from public, anon, authenticated;

-- ---- plat_perfis: só o próprio (admin vê/gerencia todos) -------------------
drop policy if exists plat_perfis_select on public.plat_perfis;
create policy plat_perfis_select on public.plat_perfis
  for select to authenticated
  using (id = (select auth.uid()) or public.plat_is_admin());

drop policy if exists plat_perfis_insert on public.plat_perfis;
create policy plat_perfis_insert on public.plat_perfis
  for insert to authenticated
  with check (id = (select auth.uid()) and papel = 'usuario');

drop policy if exists plat_perfis_update on public.plat_perfis;
create policy plat_perfis_update on public.plat_perfis
  for update to authenticated
  using (id = (select auth.uid()) or public.plat_is_admin())
  with check (id = (select auth.uid()) or public.plat_is_admin());

drop policy if exists plat_perfis_delete on public.plat_perfis;
create policy plat_perfis_delete on public.plat_perfis
  for delete to authenticated
  using (id = (select auth.uid()) or public.plat_is_admin());

-- ---- plat_config: leitura pública (vendedor precisa saber a comissão) -----
drop policy if exists plat_config_select on public.plat_config;
create policy plat_config_select on public.plat_config
  for select to anon, authenticated
  using (true);

drop policy if exists plat_config_update on public.plat_config;
create policy plat_config_update on public.plat_config
  for update to authenticated
  using (public.plat_is_admin())
  with check (public.plat_is_admin());
-- Sem policy de insert/delete: a linha única nasce neste script.

-- ---- plat_cursos: público lê aprovado; vendedor CRUD só nos próprios ------
drop policy if exists plat_cursos_select_publico on public.plat_cursos;
create policy plat_cursos_select_publico on public.plat_cursos
  for select to anon
  using (status = 'aprovado');

drop policy if exists plat_cursos_select_logado on public.plat_cursos;
create policy plat_cursos_select_logado on public.plat_cursos
  for select to authenticated
  using (status = 'aprovado'
         or vendedor_id = (select auth.uid())
         or public.plat_is_admin());

drop policy if exists plat_cursos_insert on public.plat_cursos;
create policy plat_cursos_insert on public.plat_cursos
  for insert to authenticated
  with check (vendedor_id = (select auth.uid())
              and status = 'pendente'
              and aprovado_em is null);
-- Obs.: até o admin cadastra como 'pendente' pelo front e aprova em seguida
-- (update). Pelo SQL Editor o seed já entra aprovado.

drop policy if exists plat_cursos_update on public.plat_cursos;
create policy plat_cursos_update on public.plat_cursos
  for update to authenticated
  using (vendedor_id = (select auth.uid()) or public.plat_is_admin())
  with check (vendedor_id = (select auth.uid()) or public.plat_is_admin());

drop policy if exists plat_cursos_delete on public.plat_cursos;
create policy plat_cursos_delete on public.plat_cursos
  for delete to authenticated
  using (vendedor_id = (select auth.uid()) or public.plat_is_admin());

-- ---- plat_pedidos: anon insere interesse, não lê nada ----------------------
drop policy if exists plat_pedidos_insert on public.plat_pedidos;
create policy plat_pedidos_insert on public.plat_pedidos
  for insert to anon, authenticated
  with check (exists (
    select 1 from public.plat_cursos c
    where c.id = curso_id and c.status = 'aprovado'));
-- ATENÇÃO front: inserir com Prefer: return=minimal. Pedir a linha de volta
-- (return=representation) falha para anon, porque ele não tem SELECT.

drop policy if exists plat_pedidos_select on public.plat_pedidos;
create policy plat_pedidos_select on public.plat_pedidos
  for select to authenticated
  using (public.plat_is_admin()
         or exists (select 1 from public.plat_cursos c
                    where c.id = curso_id
                      and c.vendedor_id = (select auth.uid())));

drop policy if exists plat_pedidos_update on public.plat_pedidos;
create policy plat_pedidos_update on public.plat_pedidos
  for update to authenticated
  using (public.plat_is_admin())
  with check (public.plat_is_admin());

drop policy if exists plat_pedidos_delete on public.plat_pedidos;
create policy plat_pedidos_delete on public.plat_pedidos
  for delete to authenticated
  using (public.plat_is_admin());

-- ---- plat_vendas: vendedor lê as próprias; admin lê tudo; escrita via RPC -
drop policy if exists plat_vendas_select on public.plat_vendas;
create policy plat_vendas_select on public.plat_vendas
  for select to authenticated
  using (vendedor_id = (select auth.uid()) or public.plat_is_admin());
-- Sem policies (nem grants) de insert/update/delete para anon/authenticated:
-- venda direta pelo front é negada. Entrada: plat_registrar_venda (RPC),
-- plat_atualizar_status_venda (RPC admin) ou webhook server-side.

commit;

-- ============================================================================
-- 4. PÓS-INSTALAÇÃO MANUAL (rodar depois, um passo de cada vez)
-- ============================================================================
-- a) Ative o Auth no painel (ver backend-README.md) e crie a conta do
--    Matheus pelo próprio site (signUp) para nascer o perfil via trigger.
--
-- b) Promova o Matheus a dono/admin (troque pelo e-mail real da conta dele):
--
--    update public.plat_perfis
--       set papel = 'admin', tipo = 'vendedor'
--     where lower(email) = lower('SEU_EMAIL_AQUI');
--
-- c) (Opcional) Ajuste a comissão — padrão já é 8% (lançamento):
--
--    update public.plat_config set comissao_percentual = 8.00 where id = 1;
--
-- d) SEED dos cursos reais do Matheus.
--    Pré-requisitos: conta criada + perfil existente (passos a/b).
--    NÃO invente UUID: o vendedor_id vem do perfil pelo e-mail.
--    Antes de descomentar: troque SEU_EMAIL_AQUI e preencha link_pagamento
--    (https) e/ou contato_whatsapp (só dígitos com DDI) de cada curso —
--    sem pelo menos um dos dois, o CHECK barra a inserção de propósito.
--
--    Os 8 itens abaixo são EXATAMENTE a vitrine do front (mesmos títulos,
--    para o front não duplicar vitrine local + curso remoto) e só usam
--    links que já existiam (Hotmart) + WhatsApp do Matheus. Antes de rodar,
--    confirme preço/entrega dos itens sem link e a divulgação da Planilha.
--
--    insert into public.plat_cursos
--      (vendedor_id, titulo, descricao, preco, categoria, capa_cor,
--       capa_emoji, link_pagamento, contato_whatsapp, status, aprovado_em)
--    select p.id, v.titulo, v.descricao, v.preco, v.categoria, v.capa_cor,
--           v.capa_emoji, v.link_pagamento, v.contato_whatsapp,
--           'aprovado', now()
--    from public.plat_perfis p
--    cross join (values
--      ('10 Projetos de Robótica para Começar',
--       'Planilha + tutoriais passo a passo com código para montar 10 projetos de robótica com Arduino, do zero, com guia de fundamentos e suporte no WhatsApp.',
--       47.00, 'Robótica', '#8B5CFF', '🤖',
--       'https://matheusbayer04.hotmart.host/10-projetos-de-robotica-para-comecar-planilha-tutoriais-348c1162-79b1-48d7-af3a-e1753e8a08d5',
--       '5543998245660'),
--      ('IA na Sala de Aula sem Bagunça',
--       'Material do Prof. Matheus Bayer sobre usar inteligência artificial no ensino de tecnologia com organização. Detalhes de formato e entrega combinados direto com ele no WhatsApp.',
--       24.90, 'IA', '#FF2E88', '🧠', null, '5543998245660'),
--      ('Missão Criptografia',
--       'Criptografia em Python na prática: cifra de César e desafios passo a passo para entender como mensagens secretas funcionam programando. Detalhes e entrega pelo WhatsApp.',
--       24.90, 'Programação', '#00F6FF', '🔐', null, '5543998245660'),
--      ('Livro de Colorir: Escola de Magia',
--       '30 desenhos detalhados em PDF A4 para imprimir em casa e colorir. Tema original, sem marca de terceiros. Garantia de 7 dias pela página de compra.',
--       19.90, 'Criatividade', '#8B5CFF', '🪄',
--       'https://go.hotmart.com/T109068837N', '5543998245660'),
--      ('Livro de Colorir: Robôs Fofos',
--       '30 desenhos detalhados em PDF A4 para imprimir em casa e colorir, com robôs fofos em tema original. Garantia de 7 dias pela página de compra.',
--       19.90, 'Criatividade', '#00F6FF', '🤖',
--       'https://go.hotmart.com/F109068895Q', '5543998245660'),
--      ('Livro de Colorir: Animais Fofos',
--       '30 desenhos detalhados em PDF A4 para imprimir em casa e colorir, com animais fofos em tema original. Garantia de 7 dias pela página de compra.',
--       19.90, 'Criatividade', '#FF8A00', '🐻',
--       'https://go.hotmart.com/L109068947Q', '5543998245660'),
--      ('Planilha Financeira do Autônomo',
--       'Planilha para o autônomo organizar entradas, saídas e enxergar para onde o dinheiro está indo, sem complicação. Detalhes e entrega combinados direto com o Matheus no WhatsApp.',
--       19.90, 'Negócios', '#39FF6A', '📈', null, '5543998245660'),
--      ('Preço Certo do Freelancer',
--       'Material para freelancer calcular o preço do serviço sem chutar: custos, tempo e margem na conta. Detalhes e entrega combinados direto com o Matheus no WhatsApp.',
--       19.90, 'Negócios', '#FFE600', '💰', null, '5543998245660')
--    ) as v(titulo, descricao, preco, categoria, capa_cor, capa_emoji,
--           link_pagamento, contato_whatsapp)
--    where lower(p.email) = lower('SEU_EMAIL_AQUI');
--
-- e) Conferência rápida (deve listar as policies plat_* e a config):
--
--    select tablename, policyname, roles, cmd
--      from pg_policies where tablename like 'plat\_%' order by 1, 2;
--    select * from public.plat_config;
--    select titulo, preco, status from public.plat_catalogo order by criado_em;

-- T2M Suplementos Atacado - estrutura do banco (Supabase / Postgres)
-- Rode uma vez no SQL Editor do Supabase.

-- ===== Administradores (e-mails autorizados a usar o painel) =====
create table if not exists public.admins (email text primary key);
alter table public.admins enable row level security;  -- sem políticas: ninguém lê pela API

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins a where lower(a.email) = lower(coalesce(auth.jwt() ->> 'email', '')));
$$;
grant execute on function public.is_admin() to anon, authenticated;

-- ===== Configurações da loja (linha única) =====
create table if not exists public.settings (
  id int primary key default 1 check (id = 1),
  banner_title text not null default 'T2M SUPLEMENTOS',
  banner_subtitle text not null default 'ATACADO',
  location_text text not null default 'São Luís – MA | Cidade Olímpica',
  min_order numeric(10,2) not null default 700 check (min_order >= 0),
  whatsapp text not null default '',
  banner_image text,
  updated_at timestamptz not null default now()
);
insert into public.settings (id) values (1) on conflict (id) do nothing;
alter table public.settings enable row level security;
drop policy if exists settings_read on public.settings;
create policy settings_read on public.settings for select using (true);
drop policy if exists settings_admin on public.settings;
create policy settings_admin on public.settings for update to authenticated using (public.is_admin()) with check (public.is_admin());

-- ===== Produtos =====
create table if not exists public.products (
  id bigint generated always as identity primary key,
  name text not null check (length(name) between 1 and 120),
  description text not null default '' check (length(description) <= 300),
  category text not null default 'Outros' check (length(category) <= 40),
  price numeric(10,2) not null check (price >= 0),
  image_url text,
  visible boolean not null default true,
  created_at timestamptz not null default now()
);
alter table public.products enable row level security;
drop policy if exists products_read on public.products;
create policy products_read on public.products for select using (visible or public.is_admin());
drop policy if exists products_admin on public.products;
create policy products_admin on public.products for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ===== Pedidos =====
create table if not exists public.orders (
  id bigint generated always as identity primary key,
  customer text not null,
  items jsonb not null,
  total_units int not null,
  total numeric(10,2) not null,
  status text not null default 'novo' check (status in ('novo','separado')),
  created_at timestamptz not null default now()
);
alter table public.orders enable row level security;
drop policy if exists orders_admin on public.orders;
create policy orders_admin on public.orders for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Cliente registra pedido só por esta função: preços vêm do banco e o mínimo é conferido aqui.
create or replace function public.place_order(p_customer text, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_min numeric; v_total numeric := 0; v_units int := 0; v_lines jsonb := '[]'::jsonb;
  it jsonb; p public.products%rowtype; q int; v_id bigint; v_at timestamptz;
begin
  p_customer := btrim(coalesce(p_customer, ''));
  if length(p_customer) < 2 or length(p_customer) > 80 then raise exception 'Informe seu nome.'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 300 then
    raise exception 'Carrinho vazio.'; end if;
  select min_order into v_min from public.settings where id = 1;
  for it in select * from jsonb_array_elements(p_items) loop
    q := (it ->> 'qty')::int;
    if q is null or q < 1 or q > 9999 then raise exception 'Quantidade inválida.'; end if;
    select * into p from public.products where id = (it ->> 'id')::bigint and visible;
    if not found then raise exception 'Um produto do carrinho não está mais disponível. Atualize a página.'; end if;
    v_total := v_total + p.price * q; v_units := v_units + q;
    v_lines := v_lines || jsonb_build_object('id', p.id, 'name', p.name, 'qty', q, 'price', p.price, 'subtotal', p.price * q);
  end loop;
  if v_total < coalesce(v_min, 0) then
    raise exception 'Pedido abaixo do mínimo de atacado (R$ %).', to_char(v_min, 'FM999G990D00'); end if;
  insert into public.orders (customer, items, total_units, total)
    values (p_customer, v_lines, v_units, v_total) returning id, created_at into v_id, v_at;
  return jsonb_build_object('id', v_id, 'items', v_lines, 'units', v_units, 'total', v_total, 'created_at', v_at);
end $$;
revoke all on function public.place_order(text, jsonb) from public;
grant execute on function public.place_order(text, jsonb) to anon, authenticated;

-- ===== Fotos (Storage) =====
insert into storage.buckets (id, name, public) values ('produtos', 'produtos', true)
  on conflict (id) do update set public = true;
drop policy if exists produtos_admin_select on storage.objects;
create policy produtos_admin_select on storage.objects for select to authenticated using (bucket_id = 'produtos' and public.is_admin());
drop policy if exists produtos_admin_insert on storage.objects;
create policy produtos_admin_insert on storage.objects for insert to authenticated with check (bucket_id = 'produtos' and public.is_admin());
drop policy if exists produtos_admin_update on storage.objects;
create policy produtos_admin_update on storage.objects for update to authenticated using (bucket_id = 'produtos' and public.is_admin());
drop policy if exists produtos_admin_delete on storage.objects;
create policy produtos_admin_delete on storage.objects for delete to authenticated using (bucket_id = 'produtos' and public.is_admin());

-- ===== Seu e-mail de administrador (troque abaixo) =====
-- insert into public.admins (email) values ('SEU_EMAIL_AQUI') on conflict do nothing;

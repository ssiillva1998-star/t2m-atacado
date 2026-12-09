-- T2M Suplementos - Varejo (migração aditiva: não apaga nada)
-- price = preço de atacado | visible = disponível no atacado

alter table public.products add column if not exists retail_price numeric(10,2);
alter table public.products add column if not exists promo_price numeric(10,2);
alter table public.products add column if not exists retail_visible boolean not null default false;
alter table public.products add column if not exists featured boolean not null default false;
alter table public.products alter column price drop not null;

alter table public.products drop constraint if exists products_prices_ok;
alter table public.products add constraint products_prices_ok check (
  (price is null or price >= 0) and (retail_price is null or retail_price >= 0)
  and (promo_price is null or (promo_price >= 0 and retail_price is not null and promo_price < retail_price))
  and (not visible or price is not null)
  and (not retail_visible or retail_price is not null)
) not valid;
alter table public.products validate constraint products_prices_ok;

alter table public.orders add column if not exists channel text not null default 'atacado';
alter table public.orders drop constraint if exists orders_channel_ok;
alter table public.orders add constraint orders_channel_ok check (channel in ('atacado','varejo'));

-- Atacado: só produtos com preço de atacado
drop policy if exists products_read on public.products;
create policy products_read on public.products for select using ((visible and price is not null) or public.is_admin());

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
    select * into p from public.products where id = (it ->> 'id')::bigint and visible and price is not null;
    if not found then raise exception 'Um produto do carrinho não está mais disponível. Atualize a página.'; end if;
    v_total := v_total + p.price * q; v_units := v_units + q;
    v_lines := v_lines || jsonb_build_object('id', p.id, 'name', p.name, 'qty', q, 'price', p.price, 'subtotal', p.price * q);
  end loop;
  if v_total < coalesce(v_min, 0) then
    raise exception 'Pedido abaixo do mínimo de atacado (R$ %).', replace(to_char(v_min, 'FM999990.00'), '.', ','); end if;
  insert into public.orders (customer, items, total_units, total, channel)
    values (p_customer, v_lines, v_units, v_total, 'atacado') returning id, created_at into v_id, v_at;
  return jsonb_build_object('id', v_id, 'items', v_lines, 'units', v_units, 'total', v_total, 'created_at', v_at);
end $$;
revoke all on function public.place_order(text, jsonb) from public;
grant execute on function public.place_order(text, jsonb) to anon, authenticated;

-- Varejo: lista sem preço de atacado
create or replace function public.retail_products()
returns table (id bigint, name text, description text, category text, retail_price numeric, promo_price numeric, image_url text, featured boolean)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, p.description, p.category, p.retail_price, p.promo_price, p.image_url, p.featured
  from public.products p where p.retail_visible and p.retail_price is not null
  order by p.category, p.name;
$$;
revoke all on function public.retail_products() from public;
grant execute on function public.retail_products() to anon, authenticated;

-- Varejo: pedido sem mínimo; preço = promocional (se houver) ou varejo
create or replace function public.place_retail_order(p_customer text, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_total numeric := 0; v_units int := 0; v_lines jsonb := '[]'::jsonb;
  it jsonb; p public.products%rowtype; q int; v_price numeric; v_id bigint; v_at timestamptz;
begin
  p_customer := btrim(coalesce(p_customer, ''));
  if length(p_customer) < 2 or length(p_customer) > 80 then raise exception 'Informe seu nome.'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 100 then
    raise exception 'Carrinho vazio.'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    q := (it ->> 'qty')::int;
    if q is null or q < 1 or q > 999 then raise exception 'Quantidade inválida.'; end if;
    select * into p from public.products where id = (it ->> 'id')::bigint and retail_visible and retail_price is not null;
    if not found then raise exception 'Um produto do carrinho não está mais disponível. Atualize a página.'; end if;
    v_price := coalesce(p.promo_price, p.retail_price);
    v_total := v_total + v_price * q; v_units := v_units + q;
    v_lines := v_lines || jsonb_build_object('id', p.id, 'name', p.name, 'qty', q, 'price', v_price, 'subtotal', v_price * q);
  end loop;
  insert into public.orders (customer, items, total_units, total, channel)
    values (p_customer, v_lines, v_units, v_total, 'varejo') returning id, created_at into v_id, v_at;
  return jsonb_build_object('id', v_id, 'items', v_lines, 'units', v_units, 'total', v_total, 'created_at', v_at);
end $$;
revoke all on function public.place_retail_order(text, jsonb) from public;
grant execute on function public.place_retail_order(text, jsonb) to anon, authenticated;

select count(*) as produtos, (select count(*) from public.orders) as pedidos from public.products;

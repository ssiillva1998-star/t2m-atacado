-- Esgotado + sabores (aditivo: nada é apagado)
alter table public.products add column if not exists sold_out boolean not null default false;
alter table public.products add column if not exists flavors jsonb not null default '[]'::jsonb;
alter table public.products drop constraint if exists products_flavors_ok;
alter table public.products add constraint products_flavors_ok
  check (jsonb_typeof(flavors) = 'array' and jsonb_array_length(flavors) <= 50);

-- Esgotado de fato: marcado manualmente OU todos os sabores esgotados
create or replace function public.is_sold_out(p public.products) returns boolean
language sql stable as $$
  select p.sold_out or (jsonb_array_length(p.flavors) > 0 and not exists (
    select 1 from jsonb_array_elements(p.flavors) f where coalesce((f ->> 'available')::boolean, true)));
$$;

-- Confere estoque e sabor de um item; devolve o sabor validado (ou null)
create or replace function public.check_item(p public.products, p_flavor text) returns text
language plpgsql stable as $$
declare v text := nullif(btrim(coalesce(p_flavor, '')), '');
begin
  if public.is_sold_out(p) then raise exception '% está esgotado no momento. Atualize a página.', p.name; end if;
  if jsonb_array_length(p.flavors) = 0 then return null; end if;
  if v is null then raise exception 'Escolha o sabor de %.', p.name; end if;
  if not exists (select 1 from jsonb_array_elements(p.flavors) f
                 where f ->> 'name' = v and coalesce((f ->> 'available')::boolean, true)) then
    raise exception 'O sabor % de % está esgotado. Atualize a página.', v, p.name;
  end if;
  return v;
end $$;

drop function if exists public.retail_products();
create function public.retail_products()
returns table (id bigint, name text, description text, category text, retail_price numeric, promo_price numeric,
               image_url text, featured boolean, images jsonb, sold_out boolean, flavors jsonb)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, p.description, p.category, p.retail_price, p.promo_price, p.image_url, p.featured, p.images,
         public.is_sold_out(p), p.flavors
  from public.products p where p.retail_visible and p.retail_price is not null
  order by p.category, p.name;
$$;
revoke all on function public.retail_products() from public;
grant execute on function public.retail_products() to anon, authenticated;

create or replace function public.place_order(p_customer text, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_min numeric; v_total numeric := 0; v_units int := 0; v_lines jsonb := '[]'::jsonb;
  it jsonb; p public.products%rowtype; q int; v_fl text; v_id bigint; v_at timestamptz;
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
    v_fl := public.check_item(p, it ->> 'flavor');
    v_total := v_total + p.price * q; v_units := v_units + q;
    v_lines := v_lines || jsonb_build_object('id', p.id, 'name', p.name, 'flavor', v_fl, 'qty', q, 'price', p.price, 'subtotal', p.price * q);
  end loop;
  if v_total < coalesce(v_min, 0) then
    raise exception 'Pedido abaixo do mínimo de atacado (R$ %).', replace(to_char(v_min, 'FM999990.00'), '.', ','); end if;
  insert into public.orders (customer, items, total_units, total, channel)
    values (p_customer, v_lines, v_units, v_total, 'atacado') returning id, created_at into v_id, v_at;
  return jsonb_build_object('id', v_id, 'items', v_lines, 'units', v_units, 'total', v_total, 'created_at', v_at);
end $$;
revoke all on function public.place_order(text, jsonb) from public;
grant execute on function public.place_order(text, jsonb) to anon, authenticated;

create or replace function public.place_retail_order(p_customer text, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_total numeric := 0; v_units int := 0; v_lines jsonb := '[]'::jsonb;
  it jsonb; p public.products%rowtype; q int; v_price numeric; v_fl text; v_id bigint; v_at timestamptz;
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
    v_fl := public.check_item(p, it ->> 'flavor');
    v_price := coalesce(p.promo_price, p.retail_price);
    v_total := v_total + v_price * q; v_units := v_units + q;
    v_lines := v_lines || jsonb_build_object('id', p.id, 'name', p.name, 'flavor', v_fl, 'qty', q, 'price', v_price, 'subtotal', v_price * q);
  end loop;
  insert into public.orders (customer, items, total_units, total, channel)
    values (p_customer, v_lines, v_units, v_total, 'varejo') returning id, created_at into v_id, v_at;
  return jsonb_build_object('id', v_id, 'items', v_lines, 'units', v_units, 'total', v_total, 'created_at', v_at);
end $$;
revoke all on function public.place_retail_order(text, jsonb) from public;
grant execute on function public.place_retail_order(text, jsonb) to anon, authenticated;

select count(*) as produtos from public.products;

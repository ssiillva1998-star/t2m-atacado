-- Galeria de fotos (1 a 5 por produto). Aditivo: as fotos atuais viram a foto principal.
alter table public.products add column if not exists images jsonb not null default '[]'::jsonb;
update public.products
   set images = jsonb_build_array(jsonb_build_object('thumb', image_url, 'full', image_url))
 where image_url is not null and images = '[]'::jsonb;
alter table public.products drop constraint if exists products_images_ok;
alter table public.products add constraint products_images_ok
  check (jsonb_typeof(images) = 'array' and jsonb_array_length(images) <= 5);

drop function if exists public.retail_products();
create function public.retail_products()
returns table (id bigint, name text, description text, category text, retail_price numeric, promo_price numeric, image_url text, featured boolean, images jsonb)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, p.description, p.category, p.retail_price, p.promo_price, p.image_url, p.featured, p.images
  from public.products p where p.retail_visible and p.retail_price is not null
  order by p.category, p.name;
$$;
revoke all on function public.retail_products() from public;
grant execute on function public.retail_products() to anon, authenticated;

select name, jsonb_array_length(images) as fotos from public.products order by id;

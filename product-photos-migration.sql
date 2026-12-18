-- Product photos for Jai Maa Enterprises
alter table public.products add column if not exists image_url text;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('product-photos', 'product-photos', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Product photos are publicly readable" on storage.objects;
create policy "Product photos are publicly readable"
on storage.objects for select
to public
using (bucket_id = 'product-photos');

drop policy if exists "Active office can upload product photos" on storage.objects;
create policy "Active office can upload product photos"
on storage.objects for insert
to authenticated
with check (
  bucket_id = 'product-photos'
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'office' and p.active = true
  )
);

drop policy if exists "Active office can replace product photos" on storage.objects;
create policy "Active office can replace product photos"
on storage.objects for update
to authenticated
using (
  bucket_id = 'product-photos'
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'office' and p.active = true
  )
)
with check (
  bucket_id = 'product-photos'
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'office' and p.active = true
  )
);

drop policy if exists "Active office can delete product photos" on storage.objects;
create policy "Active office can delete product photos"
on storage.objects for delete
to authenticated
using (
  bucket_id = 'product-photos'
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'office' and p.active = true
  )
);

create or replace function public.customer_catalogue_images()
returns table(id uuid, image_url text)
language plpgsql
security definer
set search_path = public
as $$
begin
  if not exists (
    select 1 from public.customer_accounts a
    where a.user_id = auth.uid() and a.approved = true
  ) then
    raise exception 'customer_account_pending_office_approval' using errcode = '42501';
  end if;
  return query
    select p.id, p.image_url
    from public.products p
    where p.catalogue_visible = true
      and p.image_url is not null
    order by p.name;
end;
$$;

revoke all on function public.customer_catalogue_images() from public;
grant execute on function public.customer_catalogue_images() to authenticated;

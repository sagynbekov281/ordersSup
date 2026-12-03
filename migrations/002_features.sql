-- ============ ДОПОЛНЕНИЯ ============
alter table profiles add column lang text not null default 'ru';
alter table orders add column cancelled_by_customer boolean not null default false;

-- Сотрудник может открывать/закрывать приём заказов (и только это)
create policy cafes_staff_update on cafes for update
  using (is_staff(id)) with check (is_staff(id));
revoke update on cafes from authenticated, anon;
grant update (is_open) on cafes to authenticated;

alter publication supabase_realtime add table menu_items, cafes;

-- ============ СОЗДАНИЕ ЗАКАЗА v2: коды ошибок + защита от спама ============
create or replace function create_order(
  p_cafe_id uuid, p_items jsonb, p_pickup timestamptz default null, p_comment text default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_order uuid; v_total numeric := 0; it jsonb; mi menu_items;
  v_qty int; v_pickup timestamptz; v_active int;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if not exists (select 1 from cafes where id = p_cafe_id and is_open) then
    raise exception 'cafe_closed';
  end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'empty_cart';
  end if;
  if jsonb_array_length(p_items) > 30 then raise exception 'bad_qty'; end if;

  select count(*) into v_active from orders
   where customer_id = auth.uid() and status in ('new','accepted','preparing','ready');
  if v_active >= 5 then raise exception 'too_many_orders'; end if;

  v_pickup := least(greatest(coalesce(p_pickup, now() + interval '15 minutes'), now()),
                    now() + interval '24 hours');

  insert into orders (cafe_id, customer_id, pickup_time, comment)
  values (p_cafe_id, auth.uid(), v_pickup, left(p_comment, 300))
  returning id into v_order;

  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := (it->>'qty')::int;
    if v_qty is null or v_qty < 1 or v_qty > 50 then raise exception 'bad_qty'; end if;

    select * into mi from menu_items
      where id = (it->>'id')::uuid and cafe_id = p_cafe_id and is_available;
    if not found then raise exception 'item_unavailable'; end if;

    insert into order_items (order_id, menu_item_id, name, price, qty)
    values (v_order, mi.id, mi.name, mi.price, v_qty);
    v_total := v_total + mi.price * v_qty;
  end loop;

  update orders set total = v_total where id = v_order;
  return v_order;
end $$;

create or replace function delete_my_account() returns void
language plpgsql security definer set search_path = public, auth as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  delete from auth.users where id = auth.uid();
end $$;

-- ============ ОТМЕНА ЗАКАЗА КЛИЕНТОМ (пока кафе не приняло) ============
create or replace function cancel_my_order(p_order uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update orders set status = 'cancelled', cancelled_by_customer = true
   where id = p_order and customer_id = auth.uid() and status = 'new';
  if not found then raise exception 'cannot_cancel'; end if;
end $$;

-- ============ ВЛАДЕЛЕЦ ДОБАВЛЯЕТ СОТРУДНИКА ПО EMAIL ============
create or replace function add_staff(p_cafe uuid, p_email text) returns void
language plpgsql security definer set search_path = public, auth as $$
declare v uuid;
begin
  if not exists (select 1 from cafe_members
                 where cafe_id = p_cafe and user_id = auth.uid() and role = 'owner') then
    raise exception 'forbidden';
  end if;
  select id into v from auth.users where lower(email) = lower(trim(p_email));
  if v is null then raise exception 'user_not_found'; end if;
  insert into cafe_members (cafe_id, user_id, role) values (p_cafe, v, 'staff')
  on conflict do nothing;
end $$;

revoke all on function cancel_my_order(uuid), add_staff(uuid, text),
  create_order(uuid, jsonb, timestamptz, text), delete_my_account() from public, anon;
grant execute on function cancel_my_order(uuid), add_staff(uuid, text),
  create_order(uuid, jsonb, timestamptz, text), delete_my_account() to authenticated;

-- ============ ФОТО БЛЮД (Storage) ============
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('menu-images', 'menu-images', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

-- файлы лежат в папке <cafe_id>/..., писать может только персонал этого кафе
create policy menu_images_read on storage.objects for select
  using (bucket_id = 'menu-images');
create policy menu_images_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'menu-images' and is_staff(((storage.foldername(name))[1])::uuid));
create policy menu_images_update on storage.objects for update to authenticated
  using (bucket_id = 'menu-images' and is_staff(((storage.foldername(name))[1])::uuid));
create policy menu_images_delete on storage.objects for delete to authenticated
  using (bucket_id = 'menu-images' and is_staff(((storage.foldername(name))[1])::uuid));

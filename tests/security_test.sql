-- Самопроверяющийся тест: печатает PASS / FAIL. Запуск: tests/run.sh
create function t_run(label text, uid uuid, q text, expect_err text default null) returns void language plpgsql as $$
declare err text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(uid::text, ''), false);
  perform set_config('role', case when uid is null then 'anon' else 'authenticated' end, false);
  begin execute q; err := null; exception when others then err := sqlerrm; end;
  perform set_config('role', 'none', false);
  if expect_err is null and err is null then raise notice 'PASS  %', label;
  elsif expect_err is not null and err ilike '%' || expect_err || '%' then raise notice 'PASS  % [%]', label, err;
  else raise notice 'FAIL  % -> %', label, coalesce(err, 'ошибки не было'); end if;
end $$;

create function t_count(label text, uid uuid, q text, expected bigint) returns void language plpgsql as $$
declare n bigint;
begin
  perform set_config('request.jwt.claim.sub', coalesce(uid::text, ''), false);
  perform set_config('role', 'authenticated', false);
  begin execute 'select count(*) from (' || q || ') s' into n; exception when others then n := -1; end;
  perform set_config('role', 'none', false);
  if n = expected then raise notice 'PASS  % (%)', label, n; else raise notice 'FAIL  % -> %, ожидали %', label, n, expected; end if;
end $$;

create function t_rows(label text, uid uuid, dml text, expected bigint) returns void language plpgsql as $$
declare n bigint;
begin
  perform set_config('request.jwt.claim.sub', coalesce(uid::text, ''), false);
  perform set_config('role', 'authenticated', false);
  begin execute dml; get diagnostics n = row_count; exception when others then n := -1; end;
  perform set_config('role', 'none', false);
  if n = expected then raise notice 'PASS  % (затронуто строк: %)', label, n; else raise notice 'FAIL  % -> %, ожидали %', label, n, expected; end if;
end $$;

create function t_assert(label text, ok boolean) returns void language plpgsql as $$
begin if ok then raise notice 'PASS  %', label; else raise notice 'FAIL  %', label; end if; end $$;

-- данные
insert into auth.users (id, email) values
 ('a0000000-0000-0000-0000-000000000001', 'a@x.kg'), ('b0000000-0000-0000-0000-000000000002', 'b@x.kg'),
 ('50000000-0000-0000-0000-000000000003', 'staff@x.kg'), ('0f000000-0000-0000-0000-000000000004', 'owner@x.kg'),
 ('50000000-0000-0000-0000-000000000005', 'staff2@x.kg');
insert into cafes (name) values ('Кафе №2');
create table t_ctx as select
  (select id from cafes where name <> 'Кафе №2') cafe, (select id from cafes where name = 'Кафе №2') cafe2,
  (select id from menu_items where name = 'Капучино') cap, (select id from menu_items where name = 'Латте') latte;
insert into menu_items (cafe_id, name, price) select cafe2, 'Чужой товар', 100 from t_ctx;
insert into cafe_members (cafe_id, user_id, role) select cafe, '50000000-0000-0000-0000-000000000003', 'staff' from t_ctx;
insert into cafe_members (cafe_id, user_id, role) select cafe, '0f000000-0000-0000-0000-000000000004', 'owner' from t_ctx;
insert into cafe_members (cafe_id, user_id, role) select cafe2, '50000000-0000-0000-0000-000000000005', 'staff' from t_ctx;
grant all on t_ctx to anon, authenticated;

\set A '\'a0000000-0000-0000-0000-000000000001\'::uuid'
\set B '\'b0000000-0000-0000-0000-000000000002\'::uuid'
\set S '\'50000000-0000-0000-0000-000000000003\'::uuid'
\set O '\'0f000000-0000-0000-0000-000000000004\'::uuid'
\set S2 '\'50000000-0000-0000-0000-000000000005\'::uuid'

\echo '== Заказы'
select t_run('A создаёт заказ', :A, $q$select create_order((select cafe from t_ctx), jsonb_build_array(jsonb_build_object('id',(select cap from t_ctx),'qty',2), jsonb_build_object('id',(select latte from t_ctx),'qty',1)), null, 'без сахара')$q$);
select t_assert('сервер посчитал итог 560', (select total from orders where customer_id = :A) = 560);
select t_assert('имя и цена скопированы в order_items', (select count(*) from order_items where name = 'Капучино' and price = 180 and qty = 2) = 1);
select t_count('A видит свой заказ', :A, 'select 1 from orders', 1);
select t_count('B не видит чужие заказы', :B, 'select 1 from orders', 0);
select t_count('B не видит чужие позиции', :B, 'select 1 from order_items', 0);
select t_run('A не может вставить заказ напрямую', :A, $q$insert into orders (cafe_id, customer_id, pickup_time, total) values ((select cafe from t_ctx), auth.uid(), now(), 1)$q$, 'row-level security');
select t_rows('A не может менять статус', :A, 'update orders set status = $$ready$$', 0);
select t_rows('A не может менять цены меню', :A, 'update menu_items set price = 1', 0);
select t_run('A не может выдать себе роль сотрудника', :A, $q$insert into cafe_members select cafe, auth.uid() from t_ctx$q$, 'row-level security');
select t_run('anon не может создать заказ', null, $q$select create_order((select cafe from t_ctx), '[]'::jsonb, null, null)$q$, 'permission denied');

\echo '== Сотрудник'
select t_count('сотрудник видит заказ кафе', :S, 'select 1 from orders', 1);
select t_rows('сотрудник ставит статус', :S, 'update orders set status = $$ready$$', 1);
select t_run('сотрудник не может менять сумму', :S, 'update orders set total = 0', 'permission denied');
select t_rows('сотрудник ставит стоп-лист', :S, 'update menu_items set is_available = false where name = $$Латте$$', 1);
select t_rows('клиент не может ставить стоп-лист', :A, 'update menu_items set is_available = false', 0);
select t_count('сотрудник другого кафе не видит заказы', :S2, 'select 1 from orders', 0);
select t_rows('сотрудник другого кафе не меняет чужое меню', :S2, 'update menu_items set price = 1 where name = $$Капучино$$', 0);
select t_rows('сотрудник меняет своё меню', :S2, 'update menu_items set price = 150 where name = $$Чужой товар$$', 1);

\echo '== Ошибки create_order'
select t_run('позиция в стоп-листе', :A, $q$select create_order((select cafe from t_ctx), jsonb_build_array(jsonb_build_object('id',(select latte from t_ctx),'qty',1)), null, null)$q$, 'item_unavailable');
select t_run('qty = 0', :A, $q$select create_order((select cafe from t_ctx), jsonb_build_array(jsonb_build_object('id',(select cap from t_ctx),'qty',0)), null, null)$q$, 'bad_qty');
select t_run('qty = 999', :A, $q$select create_order((select cafe from t_ctx), jsonb_build_array(jsonb_build_object('id',(select cap from t_ctx),'qty',999)), null, null)$q$, 'bad_qty');
select t_run('пустая корзина', :A, $q$select create_order((select cafe from t_ctx), '[]'::jsonb, null, null)$q$, 'empty_cart');
select t_run('позиция из другого кафе', :A, $q$select create_order((select cafe from t_ctx), jsonb_build_array(jsonb_build_object('id',(select id from menu_items where name = 'Чужой товар'),'qty',1)), null, null)$q$, 'item_unavailable');
select t_assert('неудачные заказы не оставили мусора', (select count(*) from orders) = 1);

\echo '== Отмена заказа'
select t_run('нельзя отменить готовый заказ', :A, $q$select cancel_my_order((select id from orders limit 1))$q$, 'cannot_cancel');
select t_run('A делает второй заказ', :A, $q$select create_order((select cafe from t_ctx), jsonb_build_array(jsonb_build_object('id',(select cap from t_ctx),'qty',1)), null, null)$q$);
select t_run('B не может отменить чужой заказ', :B, $q$select cancel_my_order((select id from orders where status = 'new'))$q$, 'cannot_cancel');
select t_run('A отменяет новый заказ', :A, $q$select cancel_my_order((select id from orders where status = 'new'))$q$);
select t_assert('отмена помечена как клиентская', (select count(*) from orders where status = 'cancelled' and cancelled_by_customer) = 1);

\echo '== Лимит активных заказов (5)'
select t_run('заказ ' || g, :A, $q$select create_order((select cafe from t_ctx), jsonb_build_array(jsonb_build_object('id',(select cap from t_ctx),'qty',1)), null, null)$q$) from generate_series(1, 4) g;
select t_run('6-й активный заказ запрещён', :A, $q$select create_order((select cafe from t_ctx), jsonb_build_array(jsonb_build_object('id',(select cap from t_ctx),'qty',1)), null, null)$q$, 'too_many_orders');

\echo '== Владелец и сотрудники'
select t_run('владелец добавляет сотрудника', :O, $q$select add_staff((select cafe from t_ctx), 'B@x.kg')$q$);
select t_assert('B теперь сотрудник', exists (select 1 from cafe_members where user_id = 'b0000000-0000-0000-0000-000000000002'));
select t_run('обычный сотрудник не может добавлять', :S, $q$select add_staff((select cafe from t_ctx), 'a@x.kg')$q$, 'forbidden');
select t_run('чужой владелец/клиент не может добавлять', :A, $q$select add_staff((select cafe from t_ctx), 'a@x.kg')$q$, 'forbidden');
select t_run('неизвестный email', :O, $q$select add_staff((select cafe from t_ctx), 'nobody@x.kg')$q$, 'user_not_found');

\echo '== Кафе'
select t_rows('клиент не может менять кафе', :A, 'update cafes set is_open = false', 0);
select t_run('сотрудник не может переименовать кафе', :S, $q$update cafes set name = 'Взлом'$q$, 'permission denied');
select t_rows('сотрудник закрывает приём заказов', :S, 'update cafes set is_open = false where id = (select cafe from t_ctx)', 1);
select t_run('при закрытом кафе заказ невозможен', :A, $q$select create_order((select cafe from t_ctx), jsonb_build_array(jsonb_build_object('id',(select cap from t_ctx),'qty',1)), null, null)$q$, 'cafe_closed');

\echo '== Фото (Storage)'
select t_run('сотрудник грузит фото в папку своего кафе', :S, $q$insert into storage.objects (bucket_id, name) select 'menu-images', cafe || '/photo.jpg' from t_ctx$q$);
select t_run('сотрудник не может грузить в чужую папку', :S, $q$insert into storage.objects (bucket_id, name) select 'menu-images', cafe2 || '/photo.jpg' from t_ctx$q$, 'row-level security');
select t_run('клиент не может грузить фото', :A, $q$insert into storage.objects (bucket_id, name) select 'menu-images', cafe || '/x.jpg' from t_ctx$q$, 'row-level security');

\echo '== Удаление аккаунта'
select t_run('A удаляет аккаунт', :A, 'select delete_my_account()');
select t_assert('заказы сохранены, клиент обезличен', (select count(*) from orders) = 6 and (select count(customer_id) from orders) = 0);
select t_assert('пользователь удалён', not exists (select 1 from auth.users where id = 'a0000000-0000-0000-0000-000000000001'));

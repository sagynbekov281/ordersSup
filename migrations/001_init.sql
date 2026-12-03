-- ============ ТАБЛИЦЫ ============
create table cafes (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  address text,
  is_open boolean not null default true
);

create table cafe_members (
  cafe_id uuid references cafes(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  role text not null default 'staff' check (role in ('staff','owner')),
  primary key (cafe_id, user_id)
);

create table profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text,
  expo_push_token text
);

create table categories (
  id uuid primary key default gen_random_uuid(),
  cafe_id uuid not null references cafes(id) on delete cascade,
  name text not null,
  sort int not null default 0
);

create table menu_items (
  id uuid primary key default gen_random_uuid(),
  cafe_id uuid not null references cafes(id) on delete cascade,
  category_id uuid references categories(id) on delete set null,
  name text not null,
  description text,
  price numeric(10,2) not null check (price >= 0),
  image_url text,
  is_available boolean not null default true
);

create table orders (
  id uuid primary key default gen_random_uuid(),
  cafe_id uuid not null references cafes(id),
  customer_id uuid references auth.users(id) on delete set null,
  status text not null default 'new'
    check (status in ('new','accepted','preparing','ready','completed','cancelled')),
  pickup_time timestamptz not null,
  comment text,
  total numeric(10,2) not null default 0,
  created_at timestamptz not null default now()
);

create table order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references orders(id) on delete cascade,
  menu_item_id uuid references menu_items(id) on delete set null,
  name text not null,
  price numeric(10,2) not null,
  qty int not null check (qty between 1 and 50)
);

create index on orders (cafe_id, status, created_at desc);
create index on orders (customer_id, created_at desc);
create index on order_items (order_id);

-- ============ ПРОВЕРКА РОЛИ ============
create or replace function is_staff(p_cafe uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from cafe_members
                 where cafe_id = p_cafe and user_id = auth.uid());
$$;

-- ============ RLS ============
alter table cafes enable row level security;
alter table cafe_members enable row level security;
alter table profiles enable row level security;
alter table categories enable row level security;
alter table menu_items enable row level security;
alter table orders enable row level security;
alter table order_items enable row level security;

create policy cafes_read on cafes for select using (true);
create policy members_read_own on cafe_members for select using (user_id = auth.uid());

create policy profiles_own on profiles for all
  using (id = auth.uid()) with check (id = auth.uid());

create policy categories_read on categories for select using (true);
create policy categories_staff_write on categories for all
  using (is_staff(cafe_id)) with check (is_staff(cafe_id));

create policy menu_read on menu_items for select using (true);
create policy menu_staff_write on menu_items for all
  using (is_staff(cafe_id)) with check (is_staff(cafe_id));

create policy orders_customer_read on orders for select using (customer_id = auth.uid());
create policy orders_staff_read on orders for select using (is_staff(cafe_id));
create policy orders_staff_update on orders for update
  using (is_staff(cafe_id)) with check (is_staff(cafe_id));
-- INSERT-политики нет намеренно: заказ создаётся только через create_order()

-- персонал может менять ТОЛЬКО статус (не цену и не клиента)
revoke update on orders from authenticated, anon;
grant update (status) on orders to authenticated;

create policy order_items_read on order_items for select using (
  exists (select 1 from orders o where o.id = order_id
          and (o.customer_id = auth.uid() or is_staff(o.cafe_id)))
);

-- ============ СОЗДАНИЕ ЗАКАЗА (цены берёт сервер) ============
create or replace function create_order(
  p_cafe_id uuid, p_items jsonb, p_pickup timestamptz default null, p_comment text default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_order uuid; v_total numeric := 0; it jsonb; mi menu_items; v_qty int; v_pickup timestamptz;
begin
  if auth.uid() is null then raise exception 'Нужно войти в аккаунт'; end if;
  if not exists (select 1 from cafes where id = p_cafe_id and is_open) then
    raise exception 'Кафе сейчас закрыто';
  end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Корзина пуста';
  end if;

  v_pickup := greatest(coalesce(p_pickup, now() + interval '15 minutes'), now());

  insert into orders (cafe_id, customer_id, pickup_time, comment)
  values (p_cafe_id, auth.uid(), v_pickup, left(p_comment, 300))
  returning id into v_order;

  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := (it->>'qty')::int;
    select * into mi from menu_items
      where id = (it->>'id')::uuid and cafe_id = p_cafe_id and is_available;
    if not found then raise exception 'Позиция недоступна (стоп-лист)'; end if;

    insert into order_items (order_id, menu_item_id, name, price, qty)
    values (v_order, mi.id, mi.name, mi.price, v_qty);
    v_total := v_total + mi.price * v_qty;
  end loop;

  update orders set total = v_total where id = v_order;
  return v_order;
end $$;

revoke all on function create_order(uuid, jsonb, timestamptz, text) from public, anon;
grant execute on function create_order(uuid, jsonb, timestamptz, text) to authenticated;

-- ============ УДАЛЕНИЕ АККАУНТА (требование Google Play) ============
create or replace function delete_my_account() returns void
language plpgsql security definer set search_path = public, auth as $$
begin
  if auth.uid() is null then raise exception 'Нужно войти в аккаунт'; end if;
  delete from auth.users where id = auth.uid();
end $$;

revoke all on function delete_my_account() from public, anon;
grant execute on function delete_my_account() to authenticated;

-- ============ REALTIME ============
alter publication supabase_realtime add table orders;

-- ============ ТЕСТОВЫЕ ДАННЫЕ ============
with c as (insert into cafes (name, address) values ('Кофейня «Тест»', 'Бишкек, ул. Примерная 1') returning id),
cat as (
  insert into categories (cafe_id, name, sort)
  select c.id, n, s from c, (values ('Кофе',1),('Выпечка',2),('Напитки',3)) v(n,s)
  returning id, cafe_id, name
)
insert into menu_items (cafe_id, category_id, name, description, price)
select cat.cafe_id, cat.id, i.name, i.descr, i.price from cat
join (values
  ('Кофе','Капучино','Эспрессо, молоко, пенка',180),
  ('Кофе','Латте','Мягкий, много молока',200),
  ('Кофе','Американо','Эспрессо с водой',140),
  ('Выпечка','Круассан','С маслом',120),
  ('Выпечка','Чизкейк','Классический',220),
  ('Напитки','Чай чёрный','Чайник 500 мл',150),
  ('Напитки','Лимонад','Домашний, 400 мл',170)
) i(cat, name, descr, price) on i.cat = cat.name;

-- ПОСЛЕ регистрации сотрудника в приложении выдайте ему роль:
-- insert into cafe_members (cafe_id, user_id)
-- values ((select id from cafes limit 1), '<UUID пользователя из Authentication → Users>');

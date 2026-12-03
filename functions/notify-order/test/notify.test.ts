// deno test --import-map=test/import_map.json --allow-env test/notify.test.ts
// deno-lint-ignore-file no-explicit-any
import { deepStrictEqual } from 'node:assert';
const assertEquals = (a: unknown, b: unknown) => deepStrictEqual(a, b);
Deno.env.set('SUPABASE_URL', 'http://x'); Deno.env.set('SUPABASE_SERVICE_ROLE_KEY', 'k'); Deno.env.set('WEBHOOK_SECRET', 's');
const { handle } = await import('../index.ts');

let sent: any[] = [];
(globalThis as any).fetch = (_u: string, init: any) => { sent.push(...JSON.parse(init.body)); return Promise.resolve(new Response('{"data":[]}')); };
const call = (body: object, secret = 's') =>
  handle(new Request('http://f', { method: 'POST', headers: { 'x-webhook-secret': secret }, body: JSON.stringify(body) }));
const reset = () => {
  sent = [];
  (globalThis as any).__db = {
    cafe_members: [{ cafe_id: 'c1', user_id: 's1' }, { cafe_id: 'c1', user_id: 's2' }, { cafe_id: 'c2', user_id: 's3' }],
    profiles: [
      { id: 'u1', expo_push_token: 'ExpoToken[client-ru]', lang: 'ru' },
      { id: 'u2', expo_push_token: 'ExpoToken[client-en]', lang: 'en' },
      { id: 's1', expo_push_token: 'ExpoToken[staff1]', lang: 'ru' },
      { id: 's2', expo_push_token: null, lang: 'ru' },
      { id: 's3', expo_push_token: 'ExpoToken[other-cafe]', lang: 'ru' },
    ],
  };
};

Deno.test('неверный секрет → 403', async () => { reset(); assertEquals((await call({}, 'bad')).status, 403); });

Deno.test('INSERT → push только сотрудникам этого кафе с токеном', async () => {
  reset();
  await call({ type: 'INSERT', record: { id: 'o1', cafe_id: 'c1', customer_id: 'u1' } });
  assertEquals(sent.map((m) => m.to), ['ExpoToken[staff1]']);
  assertEquals(sent[0].data.screen, '/(staff)/queue');
});

Deno.test('ready → русскому клиенту по-русски', async () => {
  reset();
  await call({ type: 'UPDATE', record: { id: 'o1', status: 'ready', customer_id: 'u1' }, old_record: { status: 'preparing' } });
  assertEquals(sent.length, 1);
  assertEquals(sent[0].to, 'ExpoToken[client-ru]');
  assertEquals(sent[0].title, 'Заказ готов! ☕');
});

Deno.test('ready → английскому клиенту по-английски', async () => {
  reset();
  await call({ type: 'UPDATE', record: { id: 'o1', status: 'ready', customer_id: 'u2' }, old_record: { status: 'preparing' } });
  assertEquals(sent[0].title, 'Your order is ready! ☕');
});

Deno.test('статус не изменился / промежуточный статус → без push', async () => {
  reset();
  await call({ type: 'UPDATE', record: { status: 'ready', customer_id: 'u1' }, old_record: { status: 'ready' } });
  await call({ type: 'UPDATE', record: { status: 'preparing', customer_id: 'u1' }, old_record: { status: 'accepted' } });
  assertEquals(sent.length, 0);
});

Deno.test('клиент сам отменил → без push', async () => {
  reset();
  await call({ type: 'UPDATE', record: { status: 'cancelled', cancelled_by_customer: true, customer_id: 'u1' }, old_record: { status: 'new' } });
  assertEquals(sent.length, 0);
});

Deno.test('кафе отклонило → push клиенту', async () => {
  reset();
  await call({ type: 'UPDATE', record: { status: 'cancelled', cancelled_by_customer: false, customer_id: 'u1' }, old_record: { status: 'new' } });
  assertEquals(sent[0].title, 'Заказ отменён');
});

Deno.test('нет токена у клиента → без ошибки', async () => {
  reset();
  const r = await call({ type: 'UPDATE', record: { status: 'ready', customer_id: 'nobody' }, old_record: { status: 'preparing' } });
  assertEquals(r.status, 200); assertEquals(sent.length, 0);
});

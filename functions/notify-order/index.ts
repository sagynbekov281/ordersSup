// Edge Function (Deno + TypeScript).
// Database Webhook на таблицу orders: INSERT → push сотрудникам, UPDATE → push клиенту.
import { createClient } from 'jsr:@supabase/supabase-js@2';

const supabase = createClient(
  Deno.env.get('SUPABASE_URL')!,
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, // доступен только на сервере
);

type Lang = 'ru' | 'en';
const CLIENT: Record<string, Record<Lang, { title: string; body: string }>> = {
  accepted: {
    ru: { title: 'Заказ принят', body: 'Кафе скоро начнёт готовить' },
    en: { title: 'Order accepted', body: 'The cafe will start preparing it soon' },
  },
  ready: {
    ru: { title: 'Заказ готов! ☕', body: 'Можно забирать' },
    en: { title: 'Your order is ready! ☕', body: 'Come and pick it up' },
  },
  cancelled: {
    ru: { title: 'Заказ отменён', body: 'Кафе не смогло выполнить заказ' },
    en: { title: 'Order cancelled', body: 'The cafe could not fulfil your order' },
  },
};
const STAFF: Record<Lang, { title: string; body: string }> = {
  ru: { title: 'Новый заказ', body: 'Откройте приложение, чтобы принять' },
  en: { title: 'New order', body: 'Open the app to accept it' },
};

async function sendPush(messages: object[]) {
  if (!messages.length) return new Response('no recipients');
  const res = await fetch('https://exp.host/--/api/v2/push/send', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(messages),
  });
  return new Response(await res.text(), { status: res.status });
}

const lang = (l?: string): Lang => (l === 'en' ? 'en' : 'ru');

export async function handle(req: Request): Promise<Response> {
  if (req.headers.get('x-webhook-secret') !== Deno.env.get('WEBHOOK_SECRET')) {
    return new Response('forbidden', { status: 403 });
  }
  const { type, record, old_record } = await req.json();
  if (!record) return new Response('skip');

  // Новый заказ → всем сотрудникам кафе
  if (type === 'INSERT') {
    const { data: members } = await supabase
      .from('cafe_members').select('user_id').eq('cafe_id', record.cafe_id);
    const ids = (members ?? []).map((m: { user_id: string }) => m.user_id);
    if (!ids.length) return new Response('no staff');
    const { data: profiles } = await supabase
      .from('profiles').select('expo_push_token, lang').in('id', ids).not('expo_push_token', 'is', null);
    return sendPush((profiles ?? []).map((p: { expo_push_token: string; lang: string }) => ({
      to: p.expo_push_token, sound: 'default', channelId: 'staff',
      ...STAFF[lang(p.lang)], data: { screen: '/(staff)/queue' },
    })));
  }

  // Смена статуса → клиенту
  if (type === 'UPDATE') {
    const text = CLIENT[record.status];
    if (!text || record.status === old_record?.status || !record.customer_id) return new Response('skip');
    if (record.status === 'cancelled' && record.cancelled_by_customer) return new Response('skip');
    const { data: p } = await supabase
      .from('profiles').select('expo_push_token, lang').eq('id', record.customer_id).maybeSingle();
    if (!p?.expo_push_token) return new Response('no token');
    return sendPush([{
      to: p.expo_push_token, sound: 'default', channelId: 'orders',
      ...text[lang(p.lang)], data: { screen: '/(client)/orders' },
    }]);
  }
  return new Response('skip');
}

if (import.meta.main) Deno.serve(handle);

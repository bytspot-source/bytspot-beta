export type FoodItem = { name: string; priceCents: number | null };
export type FoodDraft = {
  id?: string; name: string; cultureId: string; kind: 'home' | 'licensed'; foods: string;
  orderDays: number[]; noticeHours: string; area: string; phone: string; permitNumber: string;
};
export type FoodSave = Omit<FoodDraft, 'foods' | 'noticeHours' | 'permitNumber'> & { items: FoodItem[]; noticeHours: number; permitNumber?: string };

export const ORDER_DAYS: [number, string][] = [[1, 'Mon'], [2, 'Tue'], [3, 'Wed'], [4, 'Thu'], [5, 'Fri'], [6, 'Sat'], [7, 'Sun']];

/** One food per line, with its starting price after the last comma: "Chin chin, 8". */
export function parseFoods(text: string): FoodItem[] {
  return text.split('\n').map((line) => line.trim()).filter(Boolean).map((line) => {
    const priced = /^(.+?),\s*\$?(\d{1,4}(?:\.\d{1,2})?)$/.exec(line);
    return priced ? { name: priced[1].trim(), priceCents: Math.round(Number(priced[2]) * 100) } : { name: line, priceCents: null };
  });
}

export function foodsText(items: FoodItem[]): string {
  return items.map((item) => (item.priceCents === null ? item.name : `${item.name}, ${(item.priceCents / 100).toFixed(2)}`)).join('\n');
}

/** What to send, or the first thing to fix. The API checks the same rules. */
export function foodSave(draft: FoodDraft): { value: FoodSave } | { problem: string } {
  const { foods, noticeHours, permitNumber, ...rest } = draft;
  const items = parseFoods(foods);
  const hours = Number(noticeHours.trim() || '0');
  if (!draft.name.trim()) return { problem: "Enter the seller's name." };
  if (!draft.cultureId) return { problem: 'Pick a culture.' };
  if (!items.length) return { problem: 'List at least one food.' };
  if (items.length > 20) return { problem: 'List up to 20 foods.' };
  if (items.some((item) => item.name.length > 60)) return { problem: 'Keep each food name under 60 characters.' };
  if (!draft.orderDays.length) return { problem: 'Pick the days they take orders for.' };
  if (!Number.isInteger(hours) || hours < 0 || hours > 336) return { problem: 'Enter the notice in whole hours, up to 336 (two weeks).' };
  if (draft.area.trim().length < 2) return { problem: 'Enter the neighborhood.' };
  if (/\d/.test(draft.area)) return { problem: 'Use a neighborhood, not an address.' };
  if (draft.phone.replace(/\D/g, '').length < 10) return { problem: 'Enter the full phone number, with area code.' };
  if (draft.kind === 'licensed' && !permitNumber.trim()) return { problem: 'A licensed kitchen needs its permit number.' };
  return { value: {
    ...rest, name: draft.name.trim(), area: draft.area.trim(), phone: draft.phone.trim(), items, noticeHours: hours,
    ...(draft.kind === 'licensed' ? { permitNumber: permitNumber.trim() } : {}),
  } };
}

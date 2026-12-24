import assert from 'node:assert/strict';
import test from 'node:test';
import { foodSave, foodsText, parseFoods, type FoodDraft } from '../../admin/foodForm.ts';

const draft: FoodDraft = {
  name: " Ama's Kitchen ", cultureId: 'ghanaian', kind: 'home', foods: 'Chin chin, 8\n\nCoconut bread, $12.50\nShito', orderDays: [5, 6],
  noticeHours: '24', area: 'West End, Atlanta', phone: '(404) 555-0142', permitNumber: 'left over',
};

test('foods read one per line, with or without a price, and survive an edit', () => {
  const items = parseFoods(draft.foods);
  assert.deepEqual(items, [{ name: 'Chin chin', priceCents: 800 }, { name: 'Coconut bread', priceCents: 1250 }, { name: 'Shito', priceCents: null }]);
  assert.deepEqual(parseFoods(foodsText(items)), items);
  assert.deepEqual(parseFoods('Rice, beans and stew'), [{ name: 'Rice, beans and stew', priceCents: null }]);
});

test('a home seller is sent without a permit', () => {
  const result = foodSave(draft);
  assert.ok('value' in result);
  assert.equal(result.value.name, "Ama's Kitchen");
  assert.equal(result.value.noticeHours, 24);
  assert.equal('permitNumber' in result.value, false);
  assert.equal('foods' in result.value, false);
});

test('each missing or unsafe answer is named', () => {
  const problem = (over: Partial<FoodDraft>) => { const r = foodSave({ ...draft, ...over }); return 'problem' in r ? r.problem : null; };
  assert.match(problem({ area: '12 Main St' })!, /not an address/);
  assert.match(problem({ foods: ' \n' })!, /at least one food/);
  assert.match(problem({ orderDays: [] })!, /days/);
  assert.match(problem({ phone: '555-0142' })!, /area code/);
  assert.match(problem({ noticeHours: '1.5' })!, /whole hours/);
  assert.match(problem({ cultureId: '' })!, /culture/);
  assert.match(problem({ kind: 'licensed', permitNumber: ' ' })!, /permit/);
  assert.equal(problem({ noticeHours: '' }), null);
});

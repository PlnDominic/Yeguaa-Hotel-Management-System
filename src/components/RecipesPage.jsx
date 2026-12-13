import React, { useState } from 'react';
import DashboardLayout from './DashboardLayout';
import supabase from '../supabaseClient';
import { Field, Grid, Notice, money, useAction, useFinanceStyles, useLoad } from './finance/shared';

import Select from './ui/Select';
const RecipesPage = () => {
  const s = useFinanceStyles();
  const { busy, message, setMessage, run } = useAction();
  const [costing, reloadCosting, costingError] = useLoad(async () => {
    const { data, error } = await supabase.rpc('recipe_costing');
    if (error) throw error;
    return data;
  }, []);
  const [menu] = useLoad(async () => (await supabase.from('restaurant_menu_items').select('id, name, price, inventory_item_id').order('name')).data || [], []);
  const [items] = useLoad(async () => ((await supabase.from('inventory_items').select('*').order('name')).data || []).filter((i) => i.is_active !== false), []);
  const [recipes, reloadRecipes] = useLoad(async () => (await supabase.from('recipes').select('*, recipe_ingredients(*)')).data || [], []);
  const [editing, setEditing] = useState(null);   // { menu_item_id, yield_portions, ingredients: [{item_id, quantity}] }

  const itemName = (id) => (items || []).find((x) => x.id === id)?.name || '';
  const edit = (menuId) => {
    const r = (recipes || []).find((x) => x.menu_item_id === menuId);
    setEditing({ menu_item_id: menuId, id: r?.id || null, yield_portions: String(r?.yield_portions || 1),
      ingredients: (r?.recipe_ingredients || []).map((i) => ({ item_id: i.item_id, quantity: String(i.quantity) })).concat([{ item_id: '', quantity: '' }]) });
  };
  const save = () => run(async () => {
    const ingredients = editing.ingredients.filter((i) => i.item_id && Number(i.quantity) > 0);
    if (!ingredients.length) throw new Error('Add at least one ingredient.');
    let id = editing.id;
    if (id) {
      const { error } = await supabase.from('recipes').update({ yield_portions: Number(editing.yield_portions) || 1 }).eq('id', id);
      if (error) throw error;
      const { error: delError } = await supabase.from('recipe_ingredients').delete().eq('recipe_id', id);
      if (delError) throw delError;
    } else {
      const { data, error } = await supabase.from('recipes').insert({ menu_item_id: editing.menu_item_id, yield_portions: Number(editing.yield_portions) || 1 }).select().single();
      if (error) throw error;
      id = data.id;
    }
    return supabase.from('recipe_ingredients').insert(ingredients.map((i) => ({ recipe_id: id, item_id: i.item_id, quantity: Number(i.quantity) })));
  }, 'Recipe saved. Stock will now be deducted automatically when this dish is ordered.').then((r) => { if (r) { setEditing(null); reloadCosting(); reloadRecipes(); } });

  const costed = new Set((costing || []).map((c) => c.menu_item_id));
  const pctClass = (p) => (p == null ? '' : p > 40 ? 'text-red-600 font-semibold' : p > 33 ? 'text-amber-600' : 'text-emerald-600');

  return (
    <DashboardLayout activeLink="Recipes" title="Recipes & Costing">
      <div className="space-y-4 p-4 md:p-6">
        <p className={`text-sm ${s.muted}`}>Each dish's recipe turns into a cost per portion and a food-cost %. When the dish is ordered, its ingredients leave stock automatically and the cost of sales is posted. Dishes linked straight to one stock item keep using the bar screen's own deduction.</p>
        <Notice message={message} />
        {costingError && <Notice message={{ ok: false, text: costingError }} />}
        <Grid s={s} head={['Dish', 'Price', 'Cost per portion', 'Margin', 'Food cost %', '']}
          rows={(costing || []).map((c) => [c.name, money(c.price), money(c.cost_per_portion), money(c.margin), <span key={c.menu_item_id} className={pctClass(c.food_cost_pct)}>{c.food_cost_pct == null ? '' : `${c.food_cost_pct}%`}</span>,
            s.isManager ? <button key={`e${c.menu_item_id}`} type="button" className={s.ghost} onClick={() => { setMessage(null); edit(c.menu_item_id); }}>Edit</button> : ''])} empty="No recipes yet." />
        {s.isManager && (
          <div className="flex flex-wrap items-end gap-3">
            <Field s={s} label="Add a recipe for"><Select className={s.input} value="" onChange={(e) => e.target.value && edit(e.target.value)}><option value="">Choose a dish…</option>{(menu || []).filter((m) => !costed.has(m.id)).map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}</Select></Field>
          </div>
        )}
        {editing && (
          <div className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
            <strong>{(menu || []).find((m) => m.id === editing.menu_item_id)?.name}</strong>
            <Field s={s} label="Portions this recipe makes"><input type="number" min="0.01" step="0.01" className={s.input} value={editing.yield_portions} onChange={(e) => setEditing({ ...editing, yield_portions: e.target.value })} /></Field>
            {editing.ingredients.map((ing, i) => (
              <div key={i} className="grid grid-cols-5 gap-2">
                <Select className={`${s.input} col-span-3`} value={ing.item_id} onChange={(e) => setEditing({ ...editing, ingredients: editing.ingredients.map((x, k) => (k === i ? { ...x, item_id: e.target.value } : x)) })}><option value="">Ingredient…</option>{(items || []).map((x) => <option key={x.id} value={x.id}>{x.name} ({x.unit_of_measure}) · {money(x.unit_cost)}</option>)}</Select>
                <input className={`${s.input} col-span-2`} type="number" min="0" step="0.0001" placeholder={`Quantity${ing.item_id ? ` of ${itemName(ing.item_id)}` : ''} for the whole recipe`} value={ing.quantity} onChange={(e) => setEditing({ ...editing, ingredients: editing.ingredients.map((x, k) => (k === i ? { ...x, quantity: e.target.value } : x)) })} />
              </div>
            ))}
            <div className="flex gap-2">
              <button type="button" className={s.ghost} onClick={() => setEditing({ ...editing, ingredients: [...editing.ingredients, { item_id: '', quantity: '' }] })}>Add ingredient</button>
              <button type="button" className={s.primary} disabled={busy} onClick={save}>Save recipe</button>
              <button type="button" className={s.ghost} onClick={() => setEditing(null)}>Cancel</button>
            </div>
          </div>
        )}
      </div>
    </DashboardLayout>
  );
};

export default RecipesPage;

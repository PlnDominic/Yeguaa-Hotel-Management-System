import { useEffect, useState } from 'react';
import supabase from '../supabaseClient';
import { DEFAULT_COMPONENTS, DEFAULT_DEPARTMENTS, departmentTaxed, splitByDepartment, splitInclusive } from '../utils/tax';

/**
 * The tax components and taxed departments from hotel_settings (falls back to the standard 21% set while loading
 * or if the settings cannot be read). `split(amount, department)` returns the inclusive breakdown for a receipt.
 */
const useTaxSettings = () => {
  const [components, setComponents] = useState(DEFAULT_COMPONENTS);
  const [departments, setDepartments] = useState(DEFAULT_DEPARTMENTS);

  useEffect(() => {
    let alive = true;
    supabase.from('hotel_settings').select('key, value').in('key', ['tax_components', 'tax_departments']).then(({ data }) => {
      if (!alive || !data) return;
      data.forEach((row) => {
        if (row.key === 'tax_components' && Array.isArray(row.value)) setComponents(row.value);
        if (row.key === 'tax_departments' && row.value && typeof row.value === 'object') setDepartments(row.value);
      });
    });
    return () => { alive = false; };
  }, []);

  const split = (amount, department) => splitInclusive(amount, components, departmentTaxed(department, departments));
  const splitParts = (parts) => splitByDepartment(parts, components, departments);
  return { components, departments, split, splitParts };
};

export default useTaxSettings;

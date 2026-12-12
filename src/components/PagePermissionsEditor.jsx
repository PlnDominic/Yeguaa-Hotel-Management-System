import React from 'react';
import { ACTIONS, PAGES, defaultAccess, normalizeGrant, isFullAccessRole } from '../lib/pageCatalog';

const ACTION_LABELS = { view: 'View', create: 'Create', edit: 'Edit', delete: 'Delete' };

const groupPages = () => {
  const groups = [];
  for (const page of PAGES) {
    let group = groups.find((g) => g.name === page.group);
    if (!group) { group = { name: page.group, pages: [] }; groups.push(group); }
    group.pages.push(page);
  }
  return groups;
};

/**
 * Page access matrix for one staff member.
 *   value:    null (use the role and department defaults) or { [pageKey]: { view, create, edit, delete } }
 *   subject:  { role, department } used for the defaults and for the "full access" note
 */
const PagePermissionsEditor = ({ value, onChange, subject, disabled = false, idPrefix = 'page-perms' }) => {
  if (isFullAccessRole(subject?.role)) {
    return (
      <p className="text-sm text-gray-600 dark:text-gray-400" data-testid="page-perms-full-access">
        Administrators and managers always have full access to every page. Set the role to Staff to restrict pages.
      </p>
    );
  }

  const customised = value !== null && value !== undefined;
  const grantFor = (key) => normalizeGrant(value?.[key] || {});

  const startCustomising = () => {
    const seeded = {};
    for (const page of PAGES) seeded[page.key] = normalizeGrant(defaultAccess(subject, page.key));
    onChange(seeded);
  };

  const setGrant = (key, next) => onChange({ ...value, [key]: normalizeGrant(next) });

  const toggle = (key, action) => {
    const current = grantFor(key);
    const checked = !current[action];
    const next = { ...current, [action]: checked };
    // Turning View off removes every action; turning an action on also turns View on.
    if (action === 'view' && !checked) { next.create = false; next.edit = false; next.delete = false; }
    setGrant(key, next);
  };

  const setRow = (key, on) => setGrant(key, { view: on, create: on, edit: on, delete: on });

  return (
    <div data-testid="page-perms-editor">
      <div className="flex flex-wrap items-center gap-3 mb-3">
        <label className="inline-flex items-center gap-2 text-sm cursor-pointer">
          <input
            type="radio" name={`${idPrefix}-mode`} disabled={disabled} checked={!customised}
            onChange={() => onChange(null)} className="h-4 w-4"
          />
          Use role &amp; department defaults
        </label>
        <label className="inline-flex items-center gap-2 text-sm cursor-pointer">
          <input
            type="radio" name={`${idPrefix}-mode`} disabled={disabled} checked={customised}
            onChange={() => { if (!customised) startCustomising(); }} className="h-4 w-4"
          />
          Customise pages and actions
        </label>
      </div>

      {!customised ? (
        <p className="text-xs text-gray-500 dark:text-gray-400">
          Access follows the {subject?.department || 'department'} defaults. Choose “Customise” to decide exactly which pages this person can open and what they can do on each.
        </p>
      ) : (
        <div className="overflow-x-auto rounded-lg border border-gray-200 dark:border-gray-600">
          <table className="w-full text-sm">
            <thead className="bg-gray-100 dark:bg-gray-700 text-left">
              <tr>
                <th scope="col" className="px-3 py-2 font-medium">Page</th>
                {ACTIONS.map((a) => <th key={a} scope="col" className="px-2 py-2 font-medium text-center">{ACTION_LABELS[a]}</th>)}
                <th scope="col" className="px-2 py-2 font-medium text-center">All</th>
              </tr>
            </thead>
            <tbody>
              {groupPages().map((group) => (
                <React.Fragment key={group.name}>
                  <tr className="bg-gray-50 dark:bg-gray-800">
                    <th colSpan={ACTIONS.length + 2} scope="colgroup" className="px-3 py-1 text-xs uppercase tracking-wide text-gray-500 dark:text-gray-400 text-left">{group.name}</th>
                  </tr>
                  {group.pages.map((page) => {
                    const grant = grantFor(page.key);
                    const all = ACTIONS.every((a) => grant[a]);
                    return (
                      <tr key={page.key} className="border-t border-gray-100 dark:border-gray-700">
                        <th scope="row" className="px-3 py-1.5 font-normal text-left">{page.label}</th>
                        {ACTIONS.map((a) => (
                          <td key={a} className="px-2 py-1.5 text-center">
                            <input
                              type="checkbox" className="h-4 w-4" disabled={disabled}
                              checked={grant[a]} onChange={() => toggle(page.key, a)}
                              aria-label={`${ACTION_LABELS[a]} ${page.label}`}
                              data-testid={`perm-${page.key}-${a}`}
                            />
                          </td>
                        ))}
                        <td className="px-2 py-1.5 text-center">
                          <input
                            type="checkbox" className="h-4 w-4" disabled={disabled} checked={all}
                            onChange={() => setRow(page.key, !all)} aria-label={`All actions on ${page.label}`}
                          />
                        </td>
                      </tr>
                    );
                  })}
                </React.Fragment>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
};

export default PagePermissionsEditor;

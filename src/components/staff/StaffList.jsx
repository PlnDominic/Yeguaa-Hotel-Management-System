import React from 'react';
import { FaEdit, FaTrash } from 'react-icons/fa';
import { hrGaps } from '../hr/PersonForm';

import usePermission from '../../hooks/usePermission';
// hr: { [staffId]: HR record } when the signed-in user may see HR records (HR, managers, finance); otherwise undefined.
const StaffList = ({ staff, onEdit, onDelete, hr }) => {
  const { can } = usePermission();
  const getStatusBadgeClass = (status) => {
    switch (status) {
      case 'active':
        return 'bg-green-100 text-green-800 dark:bg-green-900 dark:text-green-300';
      case 'on_leave':
        return 'bg-yellow-100 text-yellow-800 dark:bg-yellow-900 dark:text-yellow-300';
      case 'terminated':
        return 'bg-red-100 text-red-800 dark:bg-red-900 dark:text-red-300';
      case 'suspended':
        return 'bg-orange-100 text-orange-800 dark:bg-orange-900 dark:text-orange-300';
      default:
        return 'bg-gray-100 text-gray-800 dark:bg-gray-700 dark:text-gray-300';
    }
  };

  const formatStatus = (status) => {
    return status
      .split('_')
      .map(word => word.charAt(0).toUpperCase() + word.slice(1))
      .join(' ');
  };

  const th = 'px-4 py-3 text-left text-xs font-medium uppercase tracking-wider text-gray-500 dark:text-gray-400';
  return (
    <div className="overflow-x-auto -mx-2">
      {staff.length === 0 ? (
        <p className="text-center py-10 text-gray-500 dark:text-gray-400">No staff members found</p>
      ) : (
        <table className="min-w-full">
          <thead>
            <tr className="border-b border-gray-200 dark:border-slate-700">
              {['Name', 'Position', 'Department', 'Contact', 'Status', ...(hr ? ['HR record'] : []), ''].map((h) => <th key={h} scope="col" className={th}>{h}</th>)}
            </tr>
          </thead>
          <tbody className="divide-y divide-gray-200 dark:divide-slate-700">
            {staff.map((member) => (
              <tr key={member.id} className="hover:bg-gray-500/5">
                <td className="px-4 py-3 whitespace-nowrap">
                  <div className="flex items-center">
                    {member.avatar_url ? (
                      <img className="h-10 w-10 rounded-full object-cover" src={member.avatar_url} alt="" />
                    ) : (
                      <div className="h-10 w-10 rounded-full bg-blue-500/20 text-blue-500 flex items-center justify-center font-medium">
                        {(member.first_name || '').charAt(0)}{(member.last_name || '').charAt(0)}
                      </div>
                    )}
                    <div className="ml-3">
                      <div className="text-sm font-medium">{member.first_name} {member.last_name}</div>
                      <div className="text-sm text-gray-500 dark:text-gray-400">{member.staff_no ? `${member.staff_no} · ` : ""}{member.email}</div>
                    </div>
                  </div>
                </td>
                <td className="px-4 py-3 whitespace-nowrap text-sm">{member.position}</td>
                <td className="px-4 py-3 whitespace-nowrap text-sm">{member.department}</td>
                <td className="px-4 py-3 whitespace-nowrap text-sm">{member.phone}</td>
                <td className="px-4 py-3 whitespace-nowrap">
                  <span className={`px-2 inline-flex text-xs leading-5 font-semibold rounded-full ${getStatusBadgeClass(member.status)}`}>
                    {formatStatus(member.status || '')}
                  </span>
                </td>
                {hr && (
                  <td className="px-4 py-3 whitespace-nowrap text-sm">
                    {hrGaps(hr[member.id]).length
                      ? <span className="text-amber-600" title={hrGaps(hr[member.id]).join(', ')}>Missing {hrGaps(hr[member.id]).length}</span>
                      : <span className="text-green-600">Complete</span>}
                  </td>
                )}
                <td className="px-4 py-3 whitespace-nowrap text-right">
                  {can('staff', 'edit') && (
<button type="button" onClick={() => onEdit(member)} title="Edit" aria-label="Edit"
                    className="p-2 rounded-full text-blue-500 hover:bg-gray-500/10"><FaEdit size={16} /></button>
)}
                  {can('staff', 'delete') && (
<button type="button" onClick={() => onDelete(member.id)} title="Delete" aria-label="Delete"
                    className="p-2 rounded-full text-red-500 hover:bg-gray-500/10"><FaTrash size={16} /></button>
)}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
};

export default StaffList;

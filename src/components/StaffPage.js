import React, { useState, useEffect, useCallback } from 'react';
import { useStaff } from '../context/StaffContext';
import { useUser } from '../context/UserContext';
import { useNavigate } from 'react-router-dom';
import { toast } from 'react-hot-toast';
import DashboardLayout from './DashboardLayout';
import { FaUserPlus, FaUsers, FaSearch, FaCalendarAlt } from 'react-icons/fa';
import { Section, StatCard, useFinanceStyles } from './finance/shared';
import StaffList from './staff/StaffList';
import StaffScheduler from './staff/StaffScheduler';

import StaffModal from './staff/StaffModal';

import usePermission from '../hooks/usePermission';
const StaffPage = () => {
  const { can } = usePermission();
  const { user } = useUser();
  const navigate = useNavigate();
  const {
    staff,
    loading,
    fetchStaff,
    addStaff,
    updateStaff,
    deleteStaff
  } = useStaff();

  const [activeTab, setActiveTab] = useState('staff');
  const [isModalOpen, setIsModalOpen] = useState(false);
  const [currentStaff, setCurrentStaff] = useState(null);
  const [searchTerm, setSearchTerm] = useState('');
  const [dataFetched, setDataFetched] = useState(false);

  // Use useCallback to prevent creating a new function on each render
  const loadStaffData = useCallback(() => {
    // Only fetch if not already fetched or explicitly needed
    if (!dataFetched) {
      fetchStaff();
      setDataFetched(true);
    }
  }, [dataFetched, fetchStaff]);

  useEffect(() => {
    document.title = 'Staff Management | Hotel Management System';

    // Check if user has access to this page
    if (user && (user.role === 'admin' || user.role === 'manager' || user.role === 'hr')) {
      loadStaffData();
    } else {
      toast.error('You do not have permission to access this page');
      navigate('/dashboard');
    }
  }, [user, navigate, loadStaffData]);

  const handleAddStaff = () => {
    setCurrentStaff(null);
    setIsModalOpen(true);
  };

  const handleEditStaff = (staffMember) => {
    setCurrentStaff(staffMember);
    setIsModalOpen(true);
  };

  const handleDeleteStaff = async (id) => {
    if (window.confirm('Are you sure you want to delete this staff member?')) {
      const result = await deleteStaff(id);
      if (result.success) {
        toast.success('Staff member deleted successfully');
      }
    }
  };

  const handleSaveStaff = async (staffData) => {
    let result;

    if (currentStaff) {
      result = await updateStaff(currentStaff.id, staffData);
    } else {
      result = await addStaff(staffData);
    }

    if (result.success) {
      setIsModalOpen(false);
      // Only refetch data when needed
      fetchStaff();
    }
  };

  // Memoize this filtering operation to prevent unnecessary recalculations
  const filteredStaff = React.useMemo(() =>
    staff.filter(member =>
      member.first_name?.toLowerCase().includes(searchTerm.toLowerCase()) ||
      member.last_name?.toLowerCase().includes(searchTerm.toLowerCase()) ||
      member.position?.toLowerCase().includes(searchTerm.toLowerCase()) ||
      member.department?.toLowerCase().includes(searchTerm.toLowerCase())
    ), [staff, searchTerm]);

  const renderTabContent = () => {
    switch (activeTab) {
      case 'staff':
        return (
          <StaffList
            staff={filteredStaff}
            onEdit={handleEditStaff}
            onDelete={handleDeleteStaff}
          />
        );
      case 'scheduling':
        return <StaffScheduler />;
      default:
        return <StaffList staff={filteredStaff} onEdit={handleEditStaff} onDelete={handleDeleteStaff} />;
    }
  };

  const s = useFinanceStyles();
  const active = staff.filter((m) => m.status === 'active').length;
  const onLeave = staff.filter((m) => m.status === 'on_leave').length;
  const departments = new Set(staff.map((m) => m.department).filter(Boolean)).size;
  const tabButton = (id, label, Icon) => (
    <button key={id} type="button" onClick={() => setActiveTab(id)}
      className={`inline-flex items-center gap-2 rounded-lg px-4 py-2 text-sm font-medium ${activeTab === id ? 'bg-orange-500 text-white' : s.ghost}`}>
      <Icon /> {label}
    </button>
  );

  return (
    <DashboardLayout activeLink="Staff" title="Staff">
      <div className="relative z-10">
        <div className="max-w-[1440px] mx-auto">
          <div className="grid grid-cols-1 sm:grid-cols-2 md:grid-cols-4 gap-4 mb-6 am-overview">
            <StatCard color="blue" icon="fa-users" label="Total staff" value={staff.length} sub="On the payroll list" />
            <StatCard color="green" icon="fa-user-check" label="Active" value={active} sub="Currently working" />
            <StatCard color="amber" icon="fa-umbrella-beach" label="On leave" value={onLeave} sub="Away right now" />
            <StatCard color="purple" icon="fa-sitemap" label="Departments" value={departments} sub="With staff assigned" />
          </div>

          <div className="flex flex-col sm:flex-row sm:items-center gap-3 mb-6">
            <div className="flex flex-wrap gap-2">
              {tabButton('staff', 'Staff Directory', FaUsers)}
              {tabButton('scheduling', 'Scheduling', FaCalendarAlt)}
            </div>
            {activeTab === 'staff' && (
              <div className="flex flex-1 gap-3 sm:justify-end">
                <div className="relative flex-1 sm:max-w-sm">
                  <FaSearch className={`absolute left-3 top-1/2 -translate-y-1/2 ${s.muted}`} />
                  <input type="text" placeholder="Search by name, position or department..." value={searchTerm}
                    onChange={(e) => setSearchTerm(e.target.value)} className={`${s.input} pl-10`} />
                </div>
                {can('staff', 'create') && (
<button type="button" onClick={handleAddStaff}
                  className="inline-flex items-center gap-2 rounded-lg bg-blue-600 hover:bg-blue-700 text-white text-sm font-medium px-4 py-2 whitespace-nowrap">
                  <FaUserPlus /> Add Staff
                </button>
)}
              </div>
            )}
          </div>

          <Section s={s} icon={activeTab === 'staff' ? 'fa-users' : 'fa-calendar-alt'} title={activeTab === 'staff' ? 'Staff directory' : 'Scheduling'}>
            {loading ? <p className={s.muted}>Loading…</p> : renderTabContent()}
          </Section>
        </div>
      </div>

      {isModalOpen && (
        <StaffModal isOpen={isModalOpen} onClose={() => setIsModalOpen(false)} onSave={handleSaveStaff} staff={currentStaff} />
      )}
    </DashboardLayout>
  );
};

export default StaffPage;

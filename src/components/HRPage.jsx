import React, { useState } from 'react';
import DashboardLayout from './DashboardLayout';
import { Section, Tabs, useFinanceStyles } from './finance/shared';
import PeoplePanel from './hr/PeoplePanel';
import { AttendanceView, LeavePanel } from './hr/AttendancePanel';
import PayrollPanel from './hr/PayrollPanel';
import PayrollSettings from './hr/PayrollSettings';

const HR_ROLES = ['admin', 'administrator', 'manager', 'hr', 'hr_manager', 'human_resources'];

/** HR and payroll: people (Ghana Card, SSNIT, pay), attendance, leave, monthly payroll. HR prepares, a manager or accountant approves, finance pays. */
const HRPage = () => {
  const s = useFinanceStyles();
  const [tab, setTab] = useState('people');
  const dept = String(s.user?.department || '').toLowerCase().replace(/[^a-z]+/g, '_');
  const isHr = HR_ROLES.includes(s.user?.role) || ['hr', 'human_resources'].includes(dept);
  const canApprove = s.isManager || s.user?.role === 'accountant';
  const canPay = s.isFinance;

  if (!isHr && !s.isFinance) {
    return <DashboardLayout activeLink="HR & Payroll" title="HR & Payroll"><p className={`p-6 ${s.muted}`}>This page is for HR, managers and the accountant.</p></DashboardLayout>;
  }
  return (
    <DashboardLayout activeLink="HR & Payroll" title="HR & Payroll">
      <div className="max-w-[1440px] mx-auto space-y-4">
        <Tabs s={s} value={tab} onChange={setTab} tabs={[['people', 'People'], ['attendance', 'Attendance'], ['leave', 'Leave'], ['payroll', 'Payroll'], ['settings', 'Rates & rules']]} />
        <Section s={s} icon="fa-id-card" title={{ people: 'People: Ghana Card, SSNIT and pay', attendance: 'Attendance', leave: 'Leave', payroll: 'Payroll', settings: 'SSNIT, PAYE and attendance rules' }[tab]}>
          {tab === 'people' && <PeoplePanel s={s} canEdit={isHr} />}
          {tab === 'attendance' && <AttendanceView s={s} />}
          {tab === 'leave' && <LeavePanel s={s} canEdit={isHr} />}
          {tab === 'payroll' && <PayrollPanel s={s} isHr={isHr} canApprove={canApprove} canPay={canPay} />}
          {tab === 'settings' && <PayrollSettings s={s} canEdit={s.isManager} />}
        </Section>
      </div>
    </DashboardLayout>
  );
};

export default HRPage;

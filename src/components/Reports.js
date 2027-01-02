import { HOTEL_NAME, HOTEL_WORDMARK, addReportLogo, loadBrandLogo } from '../lib/hotelBrand';
import React, { useState, useEffect, useRef, useMemo } from 'react';
import * as echarts from 'echarts';
import { useTheme } from '../context/ThemeContext';
import { useRoomReservation } from '../context/RoomReservationContext';
import DashboardLayout from './DashboardLayout';
import { saveAs } from 'file-saver';
import { jsPDF } from 'jspdf';
import autoTable from 'jspdf-autotable';
import { format, subDays, parseISO, isToday, isAfter, isBefore, addDays, differenceInDays } from 'date-fns';
import { downloadXlsx, xlsxBlob } from '../utils/exportXlsx';
import { downloadStoredFile, blobToDataUri } from '../utils/downloadFile';
import supabase from '../supabaseClient';
import { FaFilePdf, FaFileExcel, FaFileCsv, FaEye, FaShareAlt, FaDownload, FaEnvelope, FaLink, FaTimesCircle } from 'react-icons/fa';
import { v4 as uuidv4 } from 'uuid';
import { ToastContainer, toast } from 'react-toastify';
import 'react-toastify/dist/ReactToastify.css';
import { useUser } from '../context/UserContext';
import { generateBoardReportDirectly } from './BoardLevelReport';

import Select from './ui/Select';
import { DateField } from './ui/DateField';
import { fetchReportList, fetchReportFile } from '../utils/reportHistory';
import { fetchDailyReport, dailyReportPdf } from '../utils/dailyReport';
import { printPdf } from '../utils/printDocument';
import { buildFinancialReportPdf } from '../utils/reportPdf';
// Simple Toast Notification Component
const Toast = ({ message, type, onClose }) => {
  useEffect(() => {
    const timer = setTimeout(() => {
      onClose();
    }, 3000);

    return () => clearTimeout(timer);
  }, [onClose]);

  const bgColor = type === 'success' ? 'bg-green-500' :
    type === 'error' ? 'bg-red-500' :
      'bg-blue-500';

  return (
    <div className={`fixed top-4 right-4 left-4 sm:left-auto z-50 ${bgColor} text-white p-3 rounded-lg shadow-lg flex items-center sm:min-w-[300px]`}>
      <div className="flex-1">{message}</div>
      <button onClick={onClose} className="ml-3 text-white hover:text-gray-200">
        <i className="fas fa-times"></i>
      </button>
    </div>
  );
};

// Modal component for previewing and sharing reports
const ReportModal = ({
  isOpen,
  onClose,
  title,
  content,
  reportData,
  reportType,
  darkMode,
  initialTab = 'preview',
  hotelConfig,
  hotelLogo,
  coverImage,
  highlightMetrics = []
}) => {
  const [activeTab, setActiveTab] = useState(initialTab);
  const [shareEmail, setShareEmail] = useState('');
  const [shareLink, setShareLink] = useState('');
  const [shareNote, setShareNote] = useState('');
  const [sendToDirectors, setSendToDirectors] = useState(true);
  const [directorCount, setDirectorCount] = useState(null);
  const [sending, setSending] = useState(false);
  const [isLinkCopied, setIsLinkCopied] = useState(false);

  useEffect(() => {
    if (!isOpen) return;
    (async () => {
      try {
        const { data: sessionData } = await supabase.auth.getSession();
        const res = await fetch('/api/send-report', { headers: { Authorization: `Bearer ${sessionData?.session?.access_token || ''}` } });
        const out = await res.json().catch(() => ({}));
        setDirectorCount(out.success ? out.directors : null);
        if (out.success && !out.directors) setSendToDirectors(false);
      } catch { setDirectorCount(null); }
    })();
  }, [isOpen]);

  useEffect(() => {
    if (isOpen && reportData) {
      const dummyLink = `https://www.yeguaahotel.com/reports/${reportData.id || 'preview'}`;
      setShareLink(dummyLink);
    }
  }, [isOpen, reportData]);

  if (!isOpen) return null;

  const handleEmailShare = async (e) => {
    e.preventDefault();
    const extra = shareEmail.split(/[,;\s]+/).map((v) => v.trim()).filter(Boolean);
    if (!extra.length && !sendToDirectors) { toast.error('Add a recipient or tick owner and directors'); return; }
    const pdf = reportData?.fileContent || reportData?.previewData;
    if (!pdf || !String(pdf).startsWith('data:application/pdf')) { toast.error('Only PDF reports can be emailed'); return; }
    setSending(true);
    try {
      const { data: sessionData } = await supabase.auth.getSession();
      const res = await fetch('/api/send-report', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${sessionData?.session?.access_token || ''}` },
        body: JSON.stringify({
          to: extra,
          includeDirectors: sendToDirectors,
          reportName: reportData?.name || 'Report',
          filename: reportData?.filename || `${reportData?.name || 'report'}.pdf`,
          pdfBase64: pdf,
          note: shareNote,
        }),
      });
      const out = await res.json().catch(() => ({}));
      if (!res.ok || !out.success) throw new Error(out.error || 'Could not send the report');
      toast.success(`Report emailed to ${out.sent} recipient${out.sent === 1 ? '' : 's'}`);
      setShareEmail('');
      setShareNote('');
    } catch (err) {
      toast.error(err.message);
    } finally {
      setSending(false);
    }
  };

  const copyLinkToClipboard = () => {
    navigator.clipboard.writeText(shareLink).then(() => {
      setIsLinkCopied(true);
      setTimeout(() => setIsLinkCopied(false), 2000);
    });
  };

  const formatLabel = (reportData?.format || reportType || 'PDF').toString().toUpperCase();
  const isPdfFormat = formatLabel === 'PDF';
  const previewSource = isPdfFormat
    ? reportData?.fileContent || reportData?.previewData
    : reportData?.previewData || reportData?.fileContent;
  const metadata = [
    { label: 'Generated', value: reportData?.date ? new Date(reportData.date).toLocaleString() : null },
    { label: 'Prepared By', value: reportData?.generatedBy },
    { label: 'Format', value: formatLabel },
    { label: 'Filename', value: reportData?.filename }
  ].filter(item => item.value);

  const accentGradient = darkMode
    ? 'from-indigo-900/60 via-slate-900 to-slate-950'
    : 'from-indigo-100 via-white to-slate-50';

  return (
    <div className="fixed inset-0 z-50 overflow-auto bg-black/60 backdrop-blur-sm flex items-center justify-center am-rep-backdrop">
      <div className="am-rep-modal relative w-11/12 max-w-5xl overflow-hidden m-4">
        <div className="flex justify-end items-center px-4 pt-4 mb-2">
          <h2 className="text-xl font-bold sr-only">{title}</h2>
          <button onClick={onClose} className="am-rep-close"
            aria-label="Close modal">
            <FaTimesCircle size={20} />
          </button>
        </div>
        <div className="px-6">
          <div className="am-seg mb-6">
            <button
              className={`am-seg-btn${activeTab === 'preview' ? ' is-on' : ''}`}
              onClick={() => setActiveTab('preview')}
            >
              Preview
            </button>
            <button
              className={`am-seg-btn${activeTab === 'share' ? ' is-on' : ''}`}
              onClick={() => setActiveTab('share')}
            >
              Share
            </button>
          </div>
        </div>

        {activeTab === 'preview' && (
          <div className="px-6 pb-6 space-y-6" style={{ maxHeight: '70vh', overflowY: 'auto' }}>
            {/* Preview Content */}
            {previewSource && isPdfFormat ? (
              <div className="am-rep-frame overflow-hidden">
                <object data={previewSource} type="application/pdf" width="100%" height="600px">
                  <p className="p-6 text-center text-sm">
                    Your browser does not support inline PDF preview. <a href={previewSource} target="_blank" rel="noopener noreferrer" className="underline">Download the report</a>.
                  </p>
                </object>
              </div>
            ) : (
              <div className="am-rep-frame py-20 text-center">
                Preview not available for this format.
              </div>
            )}
            {previewSource && (
              <div className="flex justify-end gap-3">
                <button
                  onClick={async () => {
                    try {
                      const ext = formatLabel === 'EXCEL' ? 'xlsx' : formatLabel === 'CSV' ? 'csv' : 'pdf';
                      const ok = await downloadStoredFile(previewSource, reportData?.filename, `${reportData?.name || 'report'}.${ext}`);
                      if (!ok) toast.error('This report has no saved file to download');
                    } catch (err) {
                      console.error('Download failed', err);
                      toast.error('Could not download the report');
                    }
                  }}
                  className="am-btn am-btn-primary"
                >
                  Download Report
                </button>
              </div>
            )}
          </div>
        )}

        {activeTab === 'share' && (
          <div className="px-6 pb-6 space-y-6">
            {/* Share Content */}
            <div>
              <h3 className="text-lg font-medium mb-2">Share via Email</h3>
              <form onSubmit={handleEmailShare} className="space-y-3">
                <label className="flex items-center gap-2 text-sm">
                  <input type="checkbox" checked={sendToDirectors} disabled={directorCount === 0} onChange={(e) => setSendToDirectors(e.target.checked)} />
                  Send to the owner and directors{directorCount === 0 ? ' (none configured: set REPORT_RECIPIENTS on the server)' : directorCount ? ` (${directorCount} address${directorCount === 1 ? '' : 'es'})` : ''}
                </label>
                <input
                  type="text"
                  value={shareEmail}
                  onChange={(e) => setShareEmail(e.target.value)}
                  placeholder="Other recipients (separate several with commas)"
                  className="am-field w-full"
                />
                <textarea
                  value={shareNote}
                  onChange={(e) => setShareNote(e.target.value)}
                  rows={2}
                  placeholder="Optional message"
                  className="am-field w-full"
                />
                <div className="flex justify-end">
                  <button type="submit" disabled={sending} className="am-btn am-btn-primary">
                    <FaEnvelope className="mr-2 inline" /> {sending ? 'Sending…' : 'Send report (PDF attached)'}
                  </button>
                </div>
              </form>
            </div>
          </div>
        )}
      </div>
    </div>
  );
};

// Preview Modal Component
const PreviewModal = ({ isOpen, onClose, report, hotelLogo, hotelConfig }) => {
  const { theme } = useTheme();
  const darkMode = theme === 'dark';
  if (!isOpen || !report) return null;

  const previewSource = report.previewData || report.fileContent;

  return (
    <div className="fixed inset-0 bg-black/60 backdrop-blur-sm z-50 flex items-center justify-center p-4">
      <div className="am-rep-modal w-full max-w-6xl max-h-[92vh] overflow-hidden">
        <div className="p-4 flex justify-between items-center am-rep-bar">
          <h2 className="text-xl font-bold">{report.name}</h2>
          <button onClick={onClose} className="am-rep-close" aria-label="Close"><FaTimesCircle size={22} /></button>
        </div>
        <div className="p-4 h-full overflow-auto">
          {previewSource && (report.format === 'pdf' || report.type === 'PDF') ? (
            <object data={previewSource} type="application/pdf" width="100%" height="600px">
              <p>PDF Preview not supported</p>
            </object>
          ) : (
            <p>Preview not available</p>
          )}
        </div>
      </div>
    </div>
  );
};

const Reports = () => {
  const { user } = useUser();
  const { theme } = useTheme();
  const darkMode = theme === 'dark';

  const HOTEL_CONFIG = {
    name: HOTEL_NAME,
    tagline: 'Luxury & Excellence Redefined',
    address: 'Yeguaa (set hotel address)',
    phone: '+233 XX XXX XXXX',
    email: 'info@yeguaa-hotel.example',
    website: 'www.yeguaahotel.com',
    logo: HOTEL_WORDMARK,
    logoMark: HOTEL_WORDMARK,
    coverImage: '/hero1.jpg',
    signatureBackdrop: '/hero.jpg',
    colors: {
      primary: '#9C1026',
      secondary: '#059669',
      accent: '#dc2626',
      gold: '#d97706',
      dark: '#1C1C1E',
      light: '#f8fafc'
    }
  };

  const brandAssetCache = useRef({ logo: null, cover: null });
  const [logoDataUrl, setLogoDataUrl] = useState(null);
  const [coverImageDataUrl, setCoverImageDataUrl] = useState(null);

  // State for report parameters
  const [dateRange, setDateRange] = useState('7days');
  const [isGenerating, setIsGenerating] = useState(false);
  const [isLoading, setIsLoading] = useState(true);

  // State for data
  const [financialData, setFinancialData] = useState([]);
  const [poolVisits, setPoolVisits] = useState([]);
  const [rooms, setRooms] = useState([]);
  const [reservations, setReservations] = useState([]);

  // State for selected report type
  const [selectedReportType, setSelectedReportType] = useState('financial');
  const [dailyDate, setDailyDate] = useState(() => new Intl.DateTimeFormat('en-CA', { timeZone: 'Africa/Accra' }).format(new Date()));

  // State for report history
  const [reportHistory, setReportHistory] = useState([]);
  const [historyError, setHistoryError] = useState(false);

  // State for preview modal
  const [showPreviewModal, setShowPreviewModal] = useState(false);
  const [selectedReport, setSelectedReport] = useState(null);

  useEffect(() => {
    const loadBrandAssets = async () => {
      // Logic to load brand assets
      try {
        // Mock loading for now or implement if needed
      } catch (e) { console.error(e); }
    };
    loadBrandAssets();
  }, []);

  // Map database report to component format
  const mapDbReportToComponentFormat = (dbReport) => {
    return {
      id: dbReport.id,
      name: dbReport.name,
      date: dbReport.date,
      type: dbReport.type,
      format: dbReport.format || dbReport.type?.toLowerCase(),
      generatedBy: dbReport.generated_by,
      filename: dbReport.filename
    };
  };

  // Load report history (names and details only; each file is fetched when it is opened)
  const fetchReportHistory = async () => {
    try {
      const rows = await fetchReportList(supabase);
      setReportHistory(rows.map(mapDbReportToComponentFormat));
      setHistoryError(false);
    } catch (error) {
      console.error('Error fetching report history:', error);
      setHistoryError(true);
    }
  };

  useEffect(() => {
    fetchReportHistory();
  // eslint-disable-next-line react-hooks/exhaustive-deps -- intentional: runs on the listed triggers only
  }, []);

  const saveReportToSupabase = async (newReport) => {
    try {
      const { data, error } = await supabase
        .from('reports')
        .insert([{
          id: newReport.id,
          name: newReport.name,
          date: newReport.date,
          type: newReport.type,
          format: newReport.format || newReport.type?.toLowerCase(),
          generated_by: newReport.generatedBy,
          filename: newReport.filename,
          file_content: newReport.fileContent,
          created_at: new Date().toISOString()
        }]);

      if (error) throw error;
      return data;
    } catch (error) {
      console.error('Error saving report:', error);
      throw error;
    }
  };

  // The file is already on the user's computer by the time this runs, so a history failure must not look like the report failed.
  const saveToHistoryQuietly = async (report) => {
    try {
      await saveReportToSupabase(report);
      fetchReportHistory();
      return true;
    } catch (error) {
      toast.warn('The report was produced, but it could not be saved to Report History');
      return false;
    }
  };

  const deleteReport = async (reportId) => {
    try {
      const { error } = await supabase.from('reports').delete().eq('id', reportId);
      if (error) throw error;
      setReportHistory(prev => prev.filter(r => r.id !== reportId));
    } catch (error) {
      console.error('Error deleting report:', error);
      toast.error('Failed to delete report');
    }
  };

  const openPreviewModal = async (report) => {
    try {
      const file = await fetchReportFile(supabase, report.id);
      setSelectedReport({ ...report, ...file });
      setShowPreviewModal(true);
    } catch (error) {
      console.error('Error opening report:', error);
      toast.error('Could not open the report');
    }
  };

  const downloadReport = async (report) => {
    try {
      const { fileContent, previewData } = await fetchReportFile(supabase, report.id);
      const ext = String(report.format || report.type || 'pdf').toLowerCase().replace('excel', 'xlsx');
      const ok = await downloadStoredFile(fileContent || previewData, report.filename, `${report.name || 'report'}.${['xlsx', 'csv'].includes(ext) ? ext : 'pdf'}`);
      if (!ok) toast.error('This report has no saved file to download');
    } catch (err) {
      console.error('Download failed', err);
      toast.error('Could not download the report');
    }
  };

  const handleReportTypeChange = (e) => {
    setSelectedReportType(e.target.value);
  };

  // Generate Financial Report PDF
  const generateFinancialPdfReport = async () => {
    const days = { '7days': 7, '30days': 30, '90days': 90, '12months': 365 }[dateRange] || 7;
    const periodText = `${format(subDays(new Date(), days), 'd MMMM yyyy')} - ${format(new Date(), 'd MMMM yyyy')}`;
    const logo = logoDataUrl || await loadBrandLogo();
    const doc = buildFinancialReportPdf({ periodText, invoices: financialData, poolVisits },
      user?.fullName || user?.username || 'Management', logo);

    // Save Report
    const pdfOutput = doc.output('datauristring');
    const filename = `Financial_Report_${format(new Date(), 'yyyy-MM-dd')}.pdf`;

    // Download first, so a problem saving to Report History can never leave the user without the file
    saveAs(doc.output('blob'), filename);

    await saveToHistoryQuietly({
      id: uuidv4(),
      name: 'Financial Report',
      date: new Date().toISOString(),
      type: 'FINANCIAL',
      format: 'pdf',
      generatedBy: user?.username || 'System',
      filename: filename,
      fileContent: pdfOutput,
      previewData: pdfOutput
    });
  };

  // Generate Excel Report
  const generateExcelReport = async () => {

    // Financial Data Sheet
    const roomRevenue = financialData.reduce((sum, inv) => sum + (parseFloat(inv.room_total) || 0), 0);
    const serviceRevenue = financialData.reduce((sum, inv) => sum + (parseFloat(inv.service_total) || 0), 0);
    const poolRevenue = poolVisits.reduce((sum, visit) => sum + (parseFloat(visit.amount) || 0), 0);
    const totalRevenue = roomRevenue + serviceRevenue + poolRevenue;

    const financialSheetData = [
      ['Financial Report', format(new Date(), 'yyyy-MM-dd')],
      [''],
      ['Revenue Source', 'Amount'],
      ['Room Revenue', roomRevenue],
      ['Restaurant/Bar Revenue', serviceRevenue],
      ['Pool Revenue', poolRevenue],
      ['Total Revenue', totalRevenue]
    ];

    // Pool Visits Sheet
    const poolData = [['Date', 'Guest', 'Amount', 'Payment Method']];
    poolVisits.forEach(v => {
      poolData.push([
        format(new Date(v.visit_date || v.created_at), 'yyyy-MM-dd'),
        v.guest_name || 'Guest',
        v.amount,
        v.payment_method
      ]);
    });
    const filename = `Report_${format(new Date(), 'yyyy-MM-dd')}.xlsx`;
    try {
      const blob = await xlsxBlob([
        { name: 'Financials', rows: financialSheetData },
        { name: 'Pool Visits', rows: poolData },
      ]);
      saveAs(blob, filename);
      // Keep the file in Report History so it can be downloaded again
      await saveToHistoryQuietly({
        id: uuidv4(),
        name: 'Excel Report',
        date: new Date().toISOString(),
        type: 'EXCEL',
        format: 'excel',
        generatedBy: user?.username || 'System',
        filename: filename,
        fileContent: await blobToDataUri(blob),
        previewData: null
      });
    } catch (error) {
      console.error('Excel export failed', error);
      toast.error('Could not create the Excel file');
    }
  };

  // Generate CSV Report
  const generateCsvReport = () => {
    const roomRevenue = financialData.reduce((sum, inv) => sum + (parseFloat(inv.room_total) || 0), 0);
    const serviceRevenue = financialData.reduce((sum, inv) => sum + (parseFloat(inv.service_total) || 0), 0);
    const poolRevenue = poolVisits.reduce((sum, visit) => sum + (parseFloat(visit.amount) || 0), 0);
    const totalRevenue = roomRevenue + serviceRevenue + poolRevenue;

    const csvContent = [
      ['Revenue Source', 'Amount'],
      ['Room Revenue', roomRevenue],
      ['Restaurant/Bar Revenue', serviceRevenue],
      ['Pool Revenue', poolRevenue],
      ['Total Revenue', totalRevenue]
    ].map(e => e.join(",")).join("\n");

    // The byte order mark makes Excel read the file as UTF-8 (the cedi sign and names with accents)
    const blob = new Blob(['\ufeff', csvContent], { type: 'text/csv;charset=utf-8;' });
    const filename = `Financial_Report_${format(new Date(), 'yyyy-MM-dd')}.csv`;
    saveAs(blob, filename);

    blobToDataUri(blob).then((fileContent) => saveToHistoryQuietly({
      id: uuidv4(),
      name: 'CSV Report',
      date: new Date().toISOString(),
      type: 'CSV',
      format: 'csv',
      generatedBy: user?.username || 'System',
      filename: filename,
      fileContent,
      previewData: null
    }));
  };

  const handleGenerateReport = async () => {
    setIsGenerating(true);
    try {
      if (selectedReportType === 'daily') {
        const data = await fetchDailyReport(supabase, dailyDate);
        const preparedBy = user?.fullName || user?.username || '';
        const logo = logoDataUrl || await loadBrandLogo();
        // Keep a PDF copy in Report History (it can be downloaded or previewed there), then open the print dialog.
        const doc = dailyReportPdf(data, preparedBy, logo);
        doc.setProperties({ title: `Daily_Report_${dailyDate}` }); // the name offered by "Save as PDF" in the print dialog
        const pdf = doc.output('datauristring');
        await saveToHistoryQuietly({
          id: uuidv4(), name: `Daily Report ${dailyDate}`, date: new Date().toISOString(), type: 'DAILY', format: 'pdf',
          generatedBy: preparedBy || 'System', filename: `Daily_Report_${dailyDate}.pdf`, fileContent: pdf, previewData: pdf,
        });
        const file = doc.output('blob');
        const handOver = () => {
          saveAs(file, `Daily_Report_${dailyDate}.pdf`);
          toast.info('Daily report downloaded. Open it to print.');
        };
        if (printPdf(file, handOver)) toast.success('Daily report saved to Report History and sent to print');
        else handOver();
        return;
      }
      if (selectedReportType === 'financial') {
        await generateFinancialPdfReport();
      } else if (selectedReportType === 'board') {
        const result = await generateBoardReportDirectly(user, dateRange, HOTEL_CONFIG, logoDataUrl);

        if (result.success) {
          // Save locally
          saveAs(result.blob, result.filename);

          // Save to Report History (a failure here must not make the report look as if it failed)
          await saveToHistoryQuietly({
            id: uuidv4(),
            name: 'Board-Level Executive Report',
            date: new Date().toISOString(),
            type: 'BOARD',
            format: 'pdf',
            generatedBy: user?.fullName || user?.username || 'System',
            filename: result.filename,
            fileContent: result.dataUri,
            previewData: result.dataUri
          });
        } else {
          throw result.error || new Error('Board report generation failed');
        }
      }
      toast.success('Report generated successfully');
    } catch (error) {
      console.error('Generation failed', error);
      toast.error('Failed to generate report');
    } finally {
      setIsGenerating(false);
    }
  };

  useEffect(() => {
    const fetchData = async () => {

      try {
        let days = 7;
        let startDate = new Date();

        switch (dateRange) {
          case '30days': days = 30; break;
          case '90days': days = 90; break;
          case '12months': days = 365; break;
          default: days = 7;
        }

        const fromDate = subDays(startDate, days).toISOString();

        // Fetch invoice data
        let { data: invoicesData } = await supabase
          .from('invoices')
          .select('*')
          .gte('created_at', fromDate);

        if (invoicesData) setFinancialData(invoicesData);

        // Fetch pool visits
        let { data: poolVisitsData } = await supabase
          .from('pool_visits')
          .select('*')
          .gte('visit_date', fromDate);

        if (poolVisitsData) setPoolVisits(poolVisitsData);

        // Fetch rooms and reservations
        let { data: roomsData } = await supabase.from('rooms').select('*');
        if (roomsData) setRooms(roomsData);

        let { data: reservationsData } = await supabase
          .from('reservations')
          .select('*')
          .gte('created_at', fromDate);
        if (reservationsData) setReservations(reservationsData);

      } catch (error) {
        console.error('Error fetching data:', error);
        toast.error('Failed to load report data');
      } finally {
        setIsLoading(false);
      }
    };

    fetchData();
  }, [dateRange]);

  return (
    <DashboardLayout title="Reports & Analytics" activeLink="Reports">
      <div className="space-y-4 sm:space-y-6 custom-scrollbar p-3 sm:p-4 lg:p-6">

        {/* Header and Controls */}
        <div className="flex flex-col gap-4">
          <div>
            <h1 className="text-xl sm:text-2xl font-bold">Reports & Analytics</h1>
            <p className={`text-xs sm:text-sm ${darkMode ? 'text-slate-400' : 'text-slate-500'}`}>
              Generate and view financial, occupancy, and operational reports
            </p>
          </div>

          <div className="flex flex-col sm:flex-row flex-wrap items-stretch sm:items-center gap-2 sm:gap-3">
            {selectedReportType === 'daily' && (
              <DateField value={dailyDate} onChange={(e) => setDailyDate(e.target.value)} max={new Intl.DateTimeFormat('en-CA', { timeZone: 'Africa/Accra' }).format(new Date())}
                className={`w-full sm:w-auto p-2 sm:p-2.5 text-sm sm:text-base rounded-lg border ${darkMode ? 'bg-slate-800 border-slate-700' : 'bg-white border-gray-300'}`} aria-label="Report date" />
            )}
            {selectedReportType !== 'daily' && <Select
              value={dateRange}
              onChange={(e) => setDateRange(e.target.value)}
              className={`w-full sm:w-auto p-2 sm:p-2.5 text-sm sm:text-base rounded-lg border ${darkMode ? 'bg-slate-800 border-slate-700' : 'bg-white border-gray-300'}`}
            >
              <option value="7days">Last 7 Days</option>
              <option value="30days">Last 30 Days</option>
              <option value="90days">Last 90 Days</option>
              <option value="12months">Last 12 Months</option>
            </Select>}

            <Select
              value={selectedReportType}
              onChange={handleReportTypeChange}
              className={`w-full sm:w-auto p-2 sm:p-2.5 text-sm sm:text-base rounded-lg border ${darkMode ? 'bg-slate-800 border-slate-700' : 'bg-white border-gray-300'}`}
            >
              <option value="daily">Daily Report (one day)</option>
              <option value="financial">Financial Report</option>
              <option value="board">Board-Level Executive Report</option>
            </Select>

            <button
              onClick={handleGenerateReport}
              disabled={isGenerating}
              className="w-full sm:w-auto px-4 py-2 sm:py-2.5 text-sm sm:text-base bg-blue-600 text-white rounded-lg hover:bg-blue-700 disabled:opacity-50 font-medium"
            >
              {isGenerating ? 'Generating...' : selectedReportType === 'daily' ? 'Generate & Print' : 'Generate Report'}
            </button>

            <div className="flex gap-2 w-full sm:w-auto">
              <button onClick={generateExcelReport} className="am-btn am-btn-ghost am-rep-export flex-1 sm:flex-none flex items-center justify-center" title="Export Excel">
                <FaFileExcel className="text-lg sm:text-base" />
                <span className="ml-2 text-sm">Excel</span>
              </button>
              <button onClick={generateCsvReport} className="am-btn am-btn-ghost am-rep-export flex-1 sm:flex-none flex items-center justify-center" title="Export CSV">
                <FaFileCsv className="text-lg sm:text-base" />
                <span className="ml-2 text-sm">CSV</span>
              </button>
            </div>
          </div>
        </div>

        {/* Report History */}
        <div className="am-surface am-rep-card p-4 sm:p-6">
          <h3 className="text-base sm:text-lg font-medium mb-3 sm:mb-4 flex items-center">
            <i className={`fas fa-history mr-2 text-sm sm:text-base ${darkMode ? 'text-gray-400' : 'text-gray-500'}`}></i>
            Report History
          </h3>

          {historyError && (
            <div role="alert" className="mb-3 flex flex-wrap items-center gap-3 text-sm text-red-600">
              <span>Report History could not be loaded. Your saved reports have not been deleted.</span>
              <button onClick={fetchReportHistory} className="am-btn am-btn-ghost">Try again</button>
            </div>
          )}

          {reportHistory.length === 0 ? (historyError ? null : (
            <div className="am-rep-empty flex flex-col items-center justify-center py-10">
              <FaFilePdf className={`text-4xl mb-3 ${darkMode ? 'text-gray-500' : 'text-gray-400'}`} />
              <p className={`${darkMode ? 'text-gray-400' : 'text-gray-500'}`}>No reports generated yet.</p>
              <p className={`mt-2 text-sm ${darkMode ? 'text-gray-500' : 'text-gray-600'}`}>Generate your first report using the options above.</p>
            </div>
          )) : (
            <div className="space-y-3 sm:space-y-4">
              {/* Desktop Table Header - Hidden on Mobile */}
              <div className="am-rep-head hidden lg:flex items-center justify-between py-2 px-4">
                <div className="grid grid-cols-12 gap-2 w-full text-sm font-medium">
                  <div className="col-span-4">Report Name</div>
                  <div className="col-span-2">Date</div>
                  <div className="col-span-2">Type</div>
                  <div className="col-span-2">Author</div>
                  <div className="col-span-2 text-right">Actions</div>
                </div>
              </div>

              <div className="space-y-3 max-h-[70vh] sm:max-h-96 overflow-y-auto pr-1 custom-scrollbar">
                {reportHistory.map((report, index) => (
                  <div
                    key={report.id}
                    className="am-rep-row flex flex-col lg:grid lg:grid-cols-12 gap-3 lg:gap-2 p-3 sm:p-4 relative overflow-hidden group"
                    style={{ animationDelay: `${index * 50}ms` }}
                  >
                    {/* Mobile & Desktop: Report Name and Icon */}
                    <div className="lg:col-span-4 flex items-center relative z-10">
                      <div className="am-rep-ico flex-shrink-0 w-10 h-10 flex items-center justify-center mr-3">
                        <FaFilePdf size={18} />
                      </div>
                      <div className="flex-1 min-w-0">
                        <div className="font-medium text-sm sm:text-base line-clamp-1">{report.name}</div>
                        <div className="text-xs opacity-70 truncate">{report.filename}</div>
                      </div>
                    </div>

                    {/* Mobile: Metadata Row */}
                    <div className="lg:hidden flex flex-wrap gap-2 text-xs sm:text-sm">
                      <div className="flex items-center gap-1">
                        <i className="fas fa-calendar text-xs opacity-70"></i>
                        <span>{new Date(report.date).toLocaleDateString()}</span>
                      </div>
                      <span className="am-chip">{report.type}</span>
                      <div className="flex items-center gap-1">
                        <i className="fas fa-user text-xs opacity-70"></i>
                        <span className="truncate max-w-[120px]">{report.generatedBy}</span>
                      </div>
                    </div>

                    {/* Desktop: Date Column */}
                    <div className="hidden lg:flex lg:col-span-2 flex-col justify-center relative z-10">
                      <div className="text-sm">{new Date(report.date).toLocaleString()}</div>
                    </div>

                    {/* Desktop: Type Column */}
                    <div className="hidden lg:flex lg:col-span-2 items-center relative z-10">
                      <span className="am-chip">{report.type}</span>
                    </div>

                    {/* Desktop: Author Column */}
                    <div className="hidden lg:flex lg:col-span-2 items-center relative z-10">
                      <span className="truncate text-sm">{report.generatedBy}</span>
                    </div>

                    {/* Actions - Mobile & Desktop */}
                    <div className="lg:col-span-2 flex justify-start lg:justify-end items-center gap-2 relative z-10">
                      <button
                        onClick={() => downloadReport(report)}
                        className="am-rep-act is-dl flex items-center gap-1"
                        aria-label="Download"
                        title="Download"
                      >
                        <FaDownload size={14} />
                        <span className="lg:hidden text-xs">Download</span>
                      </button>
                      <button 
                        onClick={() => openPreviewModal(report)} 
                        className="am-rep-act flex items-center gap-1"
                        title="Preview"
                      >
                        <FaEye size={14} />
                        <span className="lg:hidden text-xs">View</span>
                      </button>
                      <button 
                        onClick={() => { if (window.confirm('Are you sure you want to delete this report?')) deleteReport(report.id); }} 
                        className="am-rep-act is-del flex items-center gap-1"
                        title="Delete"
                      >
                        <FaTimesCircle size={14} />
                        <span className="lg:hidden text-xs">Delete</span>
                      </button>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}
        </div>
      </div>
      <ReportModal
        isOpen={showPreviewModal}
        onClose={() => setShowPreviewModal(false)}
        reportData={selectedReport}
        hotelConfig={HOTEL_CONFIG}
        darkMode={darkMode}
      />
      <ToastContainer />
      <style jsx>{`
        .custom-scrollbar::-webkit-scrollbar { width: 6px; }
        .custom-scrollbar::-webkit-scrollbar-track { background: ${darkMode ? 'rgba(10, 10, 10, 0.3)' : 'rgba(241, 245, 249, 0.7)'}; border-radius: 10px; }
        .custom-scrollbar::-webkit-scrollbar-thumb { background: ${darkMode ? 'rgba(148, 163, 184, 0.5)' : 'rgba(148, 163, 184, 0.5)'}; border-radius: 10px; }
      `}</style>
    </DashboardLayout>
  );
};

export default Reports;
import React, { useRef } from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import { FaPrint, FaTimes } from 'react-icons/fa';
import { useTheme } from '../context/ThemeContext';
import { useReactToPrint } from 'react-to-print';
import useTaxSettings from '../hooks/useTaxSettings';
import { HOTEL_BAR_RESTAURANT_PHONE } from '../lib/hotelBrand';

const ReceiptModal = ({ isOpen, onClose, saleData }) => {
    const { theme } = useTheme();
    const isDarkMode = theme === 'dark';
    const componentRef = useRef();
    const { split } = useTaxSettings();

    const handlePrint = useReactToPrint({
        contentRef: componentRef,
        content: () => componentRef.current,
        // the paper copy is always black on white, whatever the screen theme
        pageStyle: '@page{margin:8mm} *{color:#000 !important;background:#fff !important;border-color:#000 !important;font-weight:600 !important} h2,th,.receipt-total,.receipt-total *{font-weight:800 !important} body{-webkit-print-color-adjust:exact;print-color-adjust:exact}',
    });

    if (!isOpen || !saleData) return null;

    const sub = isDarkMode ? 'text-gray-200' : 'text-gray-900';
    const sub2 = isDarkMode ? 'text-gray-300' : 'text-gray-800';
    const bd = isDarkMode ? 'border-gray-500' : 'border-gray-700';
    const bd2 = isDarkMode ? 'border-gray-700' : 'border-gray-400';
    const bd3 = isDarkMode ? 'border-gray-300' : 'border-gray-800';

    const tax = split(saleData.total_amount, saleData.department);

    return (
        <AnimatePresence>
            <div className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/70 backdrop-blur-sm">
                <motion.div
                    initial={{ opacity: 0, scale: 0.95 }}
                    animate={{ opacity: 1, scale: 1 }}
                    exit={{ opacity: 0, scale: 0.95 }}
                    className={`relative w-full max-w-md rounded-xl shadow-2xl overflow-hidden ${isDarkMode ? 'bg-gray-800 ring-1 ring-gray-700' : 'bg-white'}`}
                >
                    {/* Header */}
                    <div className={`flex justify-between items-center p-4 border-b ${isDarkMode ? 'border-gray-700' : 'border-gray-200'}`}>
                        <h3 className={`text-lg font-bold ${isDarkMode ? 'text-white' : 'text-gray-900'}`}>Receipt</h3>
                        <button
                            onClick={onClose}
                            className={`p-2 rounded-full hover:bg-opacity-10 ${isDarkMode ? 'hover:bg-white text-gray-400' : 'hover:bg-black text-gray-500'}`}
                        >
                            <FaTimes />
                        </button>
                    </div>

                    {/* Receipt Content (Printable Area) */}
                    <div className={`p-6 font-medium ${isDarkMode ? 'bg-gray-900 text-white' : 'bg-white text-black'}`} ref={componentRef}>
                        <div className="text-center mb-6">
                            <h2 className="text-2xl font-extrabold uppercase tracking-wider">Yeguaa Hotel</h2>
                            <p className={`text-base font-semibold ${sub}`}>{saleData.department_label || 'Sales'} Department</p>
                            <p className="text-base font-bold">Tel: {HOTEL_BAR_RESTAURANT_PHONE}</p>
                        </div>

                        <div className={`border-b-2 border-dashed ${bd} my-4`}></div>

                        <div className="flex justify-between text-base mb-2">
                            <span className={`${sub}`}>Receipt No:</span>
                            <span className="font-mono font-bold">{saleData.receipt_number}</span>
                        </div>
                        <div className="flex justify-between text-base mb-4">
                            <span className={`${sub}`}>Date:</span>
                            <span>{new Date(saleData.created_at).toLocaleString()}</span>
                        </div>

                        <table className="w-full text-base mb-4">
                            <thead>
                                <tr className={`border-b ${bd}`}>
                                    <th className="text-left py-2 font-bold">Item</th>
                                    <th className="text-center py-2">Qty</th>
                                    <th className="text-right py-2">Price</th>
                                    <th className="text-right py-2">Total</th>
                                </tr>
                            </thead>
                            <tbody>
                                {saleData.items.map((item, index) => (
                                    <tr key={index} className={`border-b ${bd2}`}>
                                        <td className="py-2">{item.item_name}</td>
                                        <td className="text-center py-2">{item.quantity}</td>
                                        <td className="text-right py-2">{parseFloat(item.unit_price).toFixed(2)}</td>
                                        <td className="text-right py-2 font-medium">{parseFloat(item.total_price).toFixed(2)}</td>
                                    </tr>
                                ))}
                            </tbody>
                        </table>

                        {tax.components.length > 0 && (
                            <div className={`text-base font-medium ${sub} space-y-1 mb-3`}>
                                <div className="flex justify-between"><span>Net amount</span><span>₵{tax.net.toFixed(2)}</span></div>
                                {tax.components.map((c) => (
                                    <div key={c.code} className="flex justify-between">
                                        <span>{c.name} ({c.rate}%)</span><span>₵{c.amount.toFixed(2)}</span>
                                    </div>
                                ))}
                                <p className={`text-xs ${sub2}`}>Prices include {tax.ratePercent}% taxes and levies.</p>
                            </div>
                        )}

                        <div className={`border-t-2 ${bd3} pt-2 mt-4 receipt-total`}>
                            <div className="flex justify-between items-center text-xl font-extrabold">
                                <span>TOTAL</span>
                                <span>₵{parseFloat(saleData.total_amount).toFixed(2)}</span>
                            </div>
                            <div className={`flex justify-between items-center text-base font-semibold ${sub} mt-1`}>
                                <span>Payment Method</span>
                                <span className="uppercase">{saleData.payment_method}</span>
                            </div>
                            {saleData.waiter && (
                                <div className={`flex justify-between items-center text-base font-semibold ${sub} mt-1`}>
                                    <span>Waiter</span>
                                    <span>{saleData.waiter}</span>
                                </div>
                            )}
                            {saleData.issued_by && (
                                <div className={`flex justify-between items-center text-base font-semibold ${sub} mt-1`}>
                                    <span>Issued by</span>
                                    <span>{saleData.issued_by}</span>
                                </div>
                            )}
                        </div>

                        <div className={`mt-8 text-center text-sm font-semibold ${sub2}`}>
                            <p>Thank you for shopping with us!</p>
                            <p>Please come again.</p>
                        </div>
                    </div>

                    {/* Footer Actions */}
                    <div className={`p-4 border-t flex gap-3 ${isDarkMode ? 'border-gray-700 bg-gray-800' : 'border-gray-200 bg-gray-50'}`}>
                        <button
                            onClick={handlePrint}
                            className="flex-1 flex items-center justify-center gap-2 bg-blue-600 hover:bg-blue-700 text-white py-2 rounded-lg font-medium transition-colors"
                        >
                            <FaPrint /> Print Receipt
                        </button>
                        <button
                            onClick={onClose}
                            className={`flex-1 py-2 rounded-lg font-medium border transition-colors ${isDarkMode
                                ? 'border-gray-600 text-gray-300 hover:bg-gray-700'
                                : 'border-gray-300 text-gray-700 hover:bg-gray-100'}`}
                        >
                            Close
                        </button>
                    </div>
                </motion.div>
            </div>
        </AnimatePresence>
    );
};

export default ReceiptModal;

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
        pageStyle: '@page{size:80mm auto;margin:0} html,body{margin:0;padding:0;width:80mm} .receipt{width:76mm;padding:2mm !important;font-size:15px !important;line-height:1.25 !important} *{color:#000 !important;background:#fff !important;border-color:#000 !important;font-weight:700 !important} h2,th,.receipt-total,.receipt-total *{font-weight:900 !important} body{-webkit-print-color-adjust:exact;print-color-adjust:exact}',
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

                    {/* Receipt Content (Printable Area) - sized for an 80 mm roll, no wasted paper */}
                    <div className={`receipt px-3 py-2 font-semibold ${isDarkMode ? 'bg-gray-900 text-white' : 'bg-white text-black'}`} style={{ fontSize: '15px', lineHeight: 1.3 }} ref={componentRef}>
                        <div className="text-center mb-2">
                            <h2 className="text-xl font-extrabold uppercase tracking-wide">Yeguaa Hotel</h2>
                            <p className="font-bold">{saleData.department_label || 'Sales'} Department</p>
                            <p className="font-extrabold">Tel: {HOTEL_BAR_RESTAURANT_PHONE}</p>
                        </div>

                        <div className={`border-b-2 border-dashed ${bd} my-1`}></div>

                        <div className="flex justify-between">
                            <span>Receipt No:</span>
                            <span className="font-mono font-extrabold">{saleData.receipt_number}</span>
                        </div>
                        {saleData.order_type && (
                            <div className="flex justify-between">
                                <span>Order type:</span>
                                <span className="font-extrabold uppercase">{saleData.order_type}</span>
                            </div>
                        )}
                        <div className="flex justify-between mb-1">
                            <span>Date:</span>
                            <span>{new Date(saleData.created_at).toLocaleString()}</span>
                        </div>

                        <table className="w-full mb-1">
                            <thead>
                                <tr className={`border-y ${bd}`}>
                                    <th className="text-left py-1 font-extrabold">Item</th>
                                    <th className="text-center py-1 font-extrabold">Qty</th>
                                    <th className="text-right py-1 font-extrabold">Price</th>
                                    <th className="text-right py-1 font-extrabold">Total</th>
                                </tr>
                            </thead>
                            <tbody>
                                {saleData.items.map((item, index) => (
                                    <tr key={index} className={`border-b ${bd2}`}>
                                        <td className="py-1 pr-1">{item.item_name}</td>
                                        <td className="text-center py-1">{item.quantity}</td>
                                        <td className="text-right py-1">{parseFloat(item.unit_price).toFixed(2)}</td>
                                        <td className="text-right py-1 font-bold">{parseFloat(item.total_price).toFixed(2)}</td>
                                    </tr>
                                ))}
                            </tbody>
                        </table>

                        {tax.components.length > 0 && (
                            <div className="mb-1">
                                <div className="flex justify-between"><span>Net amount</span><span>₵{tax.net.toFixed(2)}</span></div>
                                {tax.components.map((c) => (
                                    <div key={c.code} className="flex justify-between">
                                        <span>{c.name} ({c.rate}%)</span><span>₵{c.amount.toFixed(2)}</span>
                                    </div>
                                ))}
                                <div className="flex justify-between"><span>Total tax</span><span>₵{tax.tax.toFixed(2)}</span></div>
                                <p className="text-sm">Prices include {tax.ratePercent}% taxes and levies.</p>
                            </div>
                        )}

                        {Number(saleData.discount_amount) > 0 && (
                            <div className="text-sm">
                                <div className="flex justify-between"><span>Subtotal</span><span>₵{Number(saleData.subtotal_amount).toFixed(2)}</span></div>
                                <div className="flex justify-between"><span>{saleData.complimentary ? 'Complimentary' : 'Discount'}{saleData.discount_reason ? ` (${saleData.discount_reason})` : ''}</span><span>-₵{Number(saleData.discount_amount).toFixed(2)}</span></div>
                            </div>
                        )}
                        <div className={`border-t-2 ${bd3} pt-1 receipt-total`}>
                            <div className="flex justify-between items-center text-xl font-extrabold">
                                <span>TOTAL</span>
                                <span>₵{parseFloat(saleData.total_amount).toFixed(2)}</span>
                            </div>
                            <div className="flex justify-between items-center">
                                <span>Payment Method</span>
                                <span className="uppercase">{saleData.payment_method}</span>
                            </div>
                            {saleData.waiter && (
                                <div className="flex justify-between items-center">
                                    <span>Waiter</span>
                                    <span>{saleData.waiter}</span>
                                </div>
                            )}
                            {saleData.issued_by && (
                                <div className="flex justify-between items-center">
                                    <span>Issued by</span>
                                    <span>{saleData.issued_by}</span>
                                </div>
                            )}
                        </div>

                        <div className="mt-2 text-center text-sm font-bold">
                            <p>Thank you for your order!</p>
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

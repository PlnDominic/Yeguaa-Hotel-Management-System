import React, { useState, useEffect, useMemo } from 'react';
import supabase from '../supabaseClient';
import { getAvailableRooms } from '../services/operationsService';
import { useTheme } from '../context/ThemeContext';
import { useRoomReservation } from '../context/RoomReservationContext';
import { StepModal, Step, Field, Counter, RoomTypeCards, DateInput, ReviewList } from './ui/StepModal';
import DuplicateGuestHint from './DuplicateGuestHint';
import { toast } from 'react-hot-toast';
import useStayRates from '../hooks/useStayRates';

import Select from './ui/Select';
const NewReservationModal = ({ isOpen, onRequestClose, onAddReservation }) => {
  const { theme } = useTheme();
  const isDarkMode = theme === 'dark';
  const { createReservation, rooms, refreshData } = useRoomReservation();
  const { stayTypes, rateFor, quote } = useStayRates();

  // Initial form state
  const [formData, setFormData] = useState({
    guestName: '',
    phoneNumber: '',
    email: '',
    roomType: '',
    stayType: 'overnight',
    checkInDate: new Date(),
    checkOutDate: new Date(new Date().setDate(new Date().getDate() + 1)),
    adults: 1,
    children: 0,
    specialRequests: '',
    paymentMethod: 'Credit Card',
    depositAmount: '',
    depositMethod: 'Cash',
    depositReference: ''
  });
  const [freeRooms, setFreeRooms] = useState([]);
  const [checking, setChecking] = useState(false);
  const isoDay = (d) => (d instanceof Date ? d.toISOString().split('T')[0] : d);

  // Which rooms are free for the chosen dates, so each room type can show how many are left.
  useEffect(() => {
    if (!isOpen || !formData.checkInDate || !formData.checkOutDate) return undefined;
    let live = true;
    setChecking(true);
    getAvailableRooms({ checkIn: isoDay(formData.checkInDate), checkOut: isoDay(formData.checkOutDate) })
      .then(({ data }) => { if (live) setFreeRooms(data || []); })
      .finally(() => { if (live) setChecking(false); });
    return () => { live = false; };
  }, [isOpen, formData.checkInDate, formData.checkOutDate]);

  const typeCards = useMemo(() => {
    const map = new Map();
    for (const room of rooms) {
      if (!room.type || /^QA[\s_-]+MOCK/i.test(room.block || '')) continue;
      if (!map.has(room.type)) map.set(room.type, { type: room.type, total: 0, free: 0, sample: room });
      map.get(room.type).total += 1;
    }
    for (const room of freeRooms) if (map.has(room.type)) map.get(room.type).free += 1;
    return [...map.values()].map((t) => ({ ...t, price: rateFor(t.sample, formData.stayType) || 0 }))
      .sort((a, b) => a.price - b.price || a.type.localeCompare(b.type));
  }, [rooms, freeRooms, rateFor, formData.stayType]);

  // Error state
  const [errors, setErrors] = useState({});
  const [currentStep, setCurrentStep] = useState(1);
  const [isSubmitting, setIsSubmitting] = useState(false);

  // Handle form field changes
  const handleChange = (e) => {
    const { name, value } = e.target;
    setFormData(prev => ({
      ...prev,
      [name]: value
    }));
    // Clear error when user types
    if (errors[name]) {
      setErrors(prev => ({ ...prev, [name]: null }));
    }
  };

  // Handle date changes
  const handleDateChange = (name, date) => {
    setFormData(prev => ({
      ...prev,
      [name]: date
    }));
    if (errors[name]) {
      setErrors(prev => ({ ...prev, [name]: null }));
    }
  };

  // Form validation
  const validateStep = (step) => {
    const newErrors = {};

    if (step === 1) {
      // Guest information validation
      if (!formData.guestName.trim()) newErrors.guestName = 'Enter the guest\'s name';
      if (!formData.phoneNumber.trim()) newErrors.phoneNumber = 'Phone number is required';
      if (formData.email.trim() && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(formData.email.trim())) newErrors.email = 'Enter a valid email address';
    } else if (step === 2) {
      if (!formData.roomType) newErrors.roomType = 'Please choose a room type';
      else if (!typeCards.find((t) => t.type === formData.roomType && t.free > 0)) newErrors.roomType = 'No room of this type is free for those dates';
      if (!formData.checkInDate) newErrors.checkInDate = 'Check-in date is required';
      if (!formData.checkOutDate) newErrors.checkOutDate = 'Check-out date is required';

      // Check if check-out date is after check-in date
      if (formData.checkInDate && formData.checkOutDate &&
        formData.checkOutDate <= formData.checkInDate) {
        newErrors.checkOutDate = 'Check-out date must be after check-in date';
      }
    } else if (step === 3) {
      const dep = formData.depositAmount === '' ? 0 : Number(formData.depositAmount);
      if (formData.depositAmount !== '' && !(dep > 0)) newErrors.depositAmount = 'Enter an amount above zero, or leave it empty';
      if (dep > 0 && formData.depositMethod !== 'Cash' && !formData.depositReference.trim()) newErrors.depositReference = 'Enter the payment reference';
    }

    setErrors(newErrors);
    return Object.keys(newErrors).length === 0;
  };

  const goToNextStep = () => {
    if (validateStep(currentStep)) {
      setCurrentStep(currentStep + 1);
    }
  };

  const TOTAL_STEPS = 4;

  const goToPreviousStep = () => {
    setCurrentStep(currentStep - 1);
  };

  // Handle form submission
  const handleSubmit = async () => {
    setIsSubmitting(true);

    // Format dates as strings
    const checkInDateStr = formData.checkInDate instanceof Date
      ? formData.checkInDate.toISOString().split('T')[0]
      : formData.checkInDate;

    const checkOutDateStr = formData.checkOutDate instanceof Date
      ? formData.checkOutDate.toISOString().split('T')[0]
      : formData.checkOutDate;

    const sample = typeCards.find((t) => t.type === formData.roomType)?.sample;
    // Rooms of the chosen type that are free for these dates; the first one that books successfully is assigned.
    const candidates = freeRooms.filter((r) => r.type === formData.roomType);

    try {
      let result = { success: false, error: 'No room of this type is free for those dates' };
      for (const room of candidates) {
        result = await createReservation(room.id, {
          guestName: formData.guestName,
          phoneNumber: formData.phoneNumber,
          roomNumber: room.id,
          roomPrice: rateFor(room, formData.stayType) || room.price || (sample ? rateFor(sample, formData.stayType) : 0),
          stayType: formData.stayType,
          checkInDate: checkInDateStr,
          checkOutDate: checkOutDateStr,
          adults: formData.adults,
          children: formData.children,
          specialRequests: formData.specialRequests,
          paymentMethod: formData.paymentMethod,
          email: formData.email.trim()
        });
        if (result.success || !/not (available|found)/i.test(String(result.error))) break;
      }

      if (result.success) {
        const deposit = Number(formData.depositAmount) || 0;
        if (deposit > 0 && result.data?.id) {
          const { error: depositError } = await supabase.rpc('record_reservation_deposit', {
            p_reservation: result.data.id, p_amount: deposit, p_method: formData.depositMethod,
            p_reference: formData.depositReference.trim() || null,
          });
          if (depositError) toast.error(`Reservation saved, but the deposit was not recorded: ${depositError.message}. Take it from the reservation list.`);
          else toast.success(`Deposit of ₵${deposit.toLocaleString()} recorded`);
        }
        onAddReservation(result.data);
        refreshData();
        handleModalClose();
      } else {
        setErrors({ general: result.error || 'Failed to create reservation' });
      }
    } catch (error) {
      console.error('Error creating reservation:', error);
      setErrors({ general: error.message || 'An error occurred' });
    } finally {
      setIsSubmitting(false);
    }
  };

  // When modal is closed, reset form
  const handleModalClose = () => {
    setFormData({
      guestName: '',
      phoneNumber: '',
      email: '',
      roomType: '',
      stayType: 'overnight',
      depositAmount: '',
      depositMethod: 'Cash',
      depositReference: '',
      checkInDate: new Date(),
      checkOutDate: new Date(new Date().setDate(new Date().getDate() + 1)),
      adults: 1,
      children: 0,
      specialRequests: '',
      paymentMethod: 'Credit Card'
    });
    setErrors({});
    setCurrentStep(1);
    onRequestClose();
  };

  const setCount = (name) => (value) => setFormData(prev => ({ ...prev, [name]: value }));
  const nights = Math.max(1, Math.ceil((formData.checkOutDate - formData.checkInDate) / 86400000) || 1);
  const selectedRoom = typeCards.find((t) => t.type === formData.roomType)?.sample;
  const q = quote(selectedRoom, formData.stayType, nights);
  const total = q.total;
  const fmt = (d) => d.toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
  const money = (n) => `₵${Number(n).toLocaleString(undefined, { minimumFractionDigits: 0, maximumFractionDigits: 2 })}`;

  const recap = [
    formData.guestName && { label: 'Guest', value: formData.guestName },
    selectedRoom && { label: 'Room', value: `${selectedRoom.type} (room assigned automatically)` },
    selectedRoom && { label: 'Stay', value: `${fmt(formData.checkInDate)} → ${fmt(formData.checkOutDate)} · ${q.stayType.kind === 'flat' ? q.stayType.name : `${nights} night${nights !== 1 ? 's' : ''}`}` }
  ].filter(Boolean);

  const renderStep = () => {
    if (currentStep === 1) {
      return (
        <Step title="Guest details" lead="Who is the booking for?">
          <div className="sm-grid">
            <Field label="Name (first name is enough)" error={errors.guestName}>
              <input className="sm-input" type="text" name="guestName" value={formData.guestName} onChange={handleChange} placeholder="Enter guest name" autoComplete="off" autoFocus />
            </Field>
            <Field label="Phone number" error={errors.phoneNumber}>
              <input className="sm-input" type="tel" name="phoneNumber" value={formData.phoneNumber} onChange={handleChange} placeholder="Enter phone number" autoComplete="off" />
            </Field>
            <Field label="Email (optional, for confirmation)" error={errors.email}>
              <input className="sm-input" type="email" name="email" value={formData.email} onChange={handleChange} placeholder="guest@example.com" autoComplete="off" />
            </Field>
            <Field label="Adults"><Counter name="adults" value={formData.adults} min={1} max={6} onChange={setCount('adults')} /></Field>
            <Field label="Children"><Counter name="children" value={formData.children} min={0} max={4} onChange={setCount('children')} /></Field>
            <div className="sm-span">
              <DuplicateGuestHint name={formData.guestName} phone={formData.phoneNumber} />
            </div>
          </div>
        </Step>
      );
    }
    if (currentStep === 2) {
      return (
        <Step title="Room & dates" lead="Choose an available room and the length of stay.">
          {errors.roomType && <p className="sm-error" style={{ marginBottom: 12 }}>{errors.roomType}</p>}
          <RoomTypeCards
            types={typeCards}
            selected={formData.roomType}
            loading={checking}
            onSelect={(type) => handleChange({ target: { name: 'roomType', value: type } })}
          />
          <p className="sm-hint">A free room of this type is assigned when you confirm. Change the dates to see what is free.</p>
          {stayTypes.length > 1 && (
            <div className="sm-grid">
              <Field label="Stay type">
                <Select className="sm-select" name="stayType" value={formData.stayType} onChange={handleChange}>
                  {stayTypes.map(t => <option key={t.code} value={t.code}>{t.name}</option>)}
                </Select>
              </Field>
              {selectedRoom && !rateFor(selectedRoom, formData.stayType) && <p className="sm-error">No {q.stayType.name.toLowerCase()} rate is set for this room type.</p>}
              {q.note && <p className="sm-hint">{q.note}</p>}
            </div>
          )}
          <div className="sm-grid">
            <Field label="Check-in" error={errors.checkInDate}>
              <DateInput selected={formData.checkInDate} onChange={(date) => handleDateChange('checkInDate', date)} />
            </Field>
            <Field label="Check-out" error={errors.checkOutDate}>
              <DateInput selected={formData.checkOutDate} onChange={(date) => handleDateChange('checkOutDate', date)} minDate={formData.checkInDate} />
            </Field>
          </div>
        </Step>
      );
    }
    if (currentStep === 3) {
      return (
        <Step title="Payment & notes" lead="How will the guest pay, and is there anything we should prepare?">
          <div className="sm-grid">
            <Field label="Payment method">
              <Select className="sm-select" name="paymentMethod" value={formData.paymentMethod} onChange={handleChange}>
                {['Credit Card', 'Debit Card', 'Cash', 'Bank Transfer', 'Mobile Money'].map(m => <option key={m} value={m}>{m}</option>)}
              </Select>
            </Field>
            <Field label="Deposit amount (₵, optional)" error={errors.depositAmount}>
              <input className="sm-input" type="number" min="0" step="0.01" name="depositAmount" value={formData.depositAmount} onChange={handleChange} placeholder="0.00" />
            </Field>
            {formData.depositAmount !== '' && (
              <Field label="Deposit paid by">
                <Select className="sm-select" name="depositMethod" value={formData.depositMethod} onChange={handleChange}>
                  {['Cash', 'Mobile money', 'Card', 'Bank transfer'].map(m => <option key={m} value={m}>{m}</option>)}
                </Select>
              </Field>
            )}
            {formData.depositAmount !== '' && formData.depositMethod !== 'Cash' && (
              <Field label="Payment reference" error={errors.depositReference}>
                <input className="sm-input" type="text" name="depositReference" value={formData.depositReference} onChange={handleChange} autoComplete="off" />
              </Field>
            )}
            <Field label="Special requests" span>
              <textarea className="sm-textarea" name="specialRequests" value={formData.specialRequests} onChange={handleChange} placeholder="Any special requirements..." />
            </Field>
          </div>
        </Step>
      );
    }
    return (
      <Step title="Review & confirm" lead="Check everything before creating the reservation.">
        <ReviewList rows={[
          ['Guest', formData.guestName],
          ['Phone', formData.phoneNumber],
          ['Email', formData.email || 'Not provided'],
          ['Room type', selectedRoom ? `${selectedRoom.type} · ${q.stayType.name} · ${money(q.rate || 0)}${q.stayType.kind === 'flat' ? '' : '/night'}` : 'N/A'],
          ['Dates', `${fmt(formData.checkInDate)} – ${fmt(formData.checkOutDate)} (${nights} night${nights !== 1 ? 's' : ''})`],
          ['Guests', `${formData.adults} adult${formData.adults !== 1 ? 's' : ''}, ${formData.children} child${formData.children !== 1 ? 'ren' : ''}`],
          ['Payment', formData.paymentMethod],
          ['Deposit', Number(formData.depositAmount) > 0 ? `${money(formData.depositAmount)} · ${formData.depositMethod}${formData.depositReference ? ` · ${formData.depositReference}` : ''}` : 'None'],
          ['Special requests', formData.specialRequests || 'None']
        ]} />
        {errors.general && <div role="alert" className="sm-alert">{errors.general}</div>}
      </Step>
    );
  };

  return (
    <StepModal
      isOpen={isOpen}
      onClose={handleModalClose}
      isDarkMode={isDarkMode}
      title="New reservation"
      steps={['Guest', 'Room & dates', 'Payment', 'Review']}
      current={currentStep - 1}
      recap={recap}
      total={selectedRoom ? { label: `${q.stayType.kind === 'flat' ? q.stayType.name : `${nights} night${nights !== 1 ? 's' : ''}`} · Total`, value: money(total) } : null}
      onBack={goToPreviousStep}
      onNext={currentStep < TOTAL_STEPS ? goToNextStep : handleSubmit}
      nextLabel={currentStep < TOTAL_STEPS ? 'Continue' : (isSubmitting ? 'Processing…' : 'Confirm reservation')}
      finalStep={currentStep === TOTAL_STEPS}
      busy={isSubmitting}
    >
      {renderStep()}
    </StepModal>
  );
};

export default NewReservationModal;

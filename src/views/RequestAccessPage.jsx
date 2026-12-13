import HotelWordmark from '../components/HotelWordmark';
import React, { useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { useTheme } from '../context/ThemeContext';
import supabase from '../supabaseClient';
import { createAccessRequest } from '../api/accessRequestService';

import Select from '../components/ui/Select';
// Same look as the sign-in page
const inputClass = 'block w-full px-3 py-3 border-0 rounded-lg bg-white text-gray-900 placeholder-gray-400 shadow-[0_4px_14px_rgba(0,0,0,0.10)] focus:outline-none focus:ring-2 focus:ring-[#FA243C]/40 focus:shadow-[0_8px_22px_rgba(0,0,0,0.14)] transition-all';
const labelClass = 'block text-sm font-semibold text-gray-700';
const brand = { color: '#FA243C' };

const Footer = () => (
  <div className="text-center mt-6">
    <p className="text-gray-400 text-xs">
      © {new Date().getFullYear()} Yeguaa HMS • Powered by <a href="https://www.ecstasytechnologies.com" target="_blank" rel="noopener noreferrer" className="font-semibold hover:underline" style={brand}>Ecstasy Technologies</a>
    </p>
  </div>
);

const Field = ({ name, label, error: fieldError, children }) => (
  <div className="space-y-2">
    <label htmlFor={name} className={labelClass}>{label}</label>
    {children}
    {fieldError && <p className="text-sm text-red-600">{fieldError}</p>}
  </div>
);

const RequestAccessPage = () => {
  const navigate = useNavigate();
  const { theme } = useTheme();
  const isDarkMode = theme === 'dark';

  const [formData, setFormData] = useState({
    full_name: '',
    email: '',
    position: '',
    department: '',
    contact_number: '',
    reason: ''
  });
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [error, setError] = useState('');
  const [success, setSuccess] = useState(false);
  const [touched, setTouched] = useState({});

  // Available departments
  const departments = [
    { value: 'front_desk', label: 'Front Desk' },
    { value: 'housekeeping', label: 'Housekeeping' },
    { value: 'food_beverage', label: 'Food & Beverage' },
    { value: 'maintenance', label: 'Maintenance' },
    { value: 'management', label: 'Management' },
    { value: 'hr', label: 'Human Resources' },
    { value: 'accounting', label: 'Accounting' },
    { value: 'other', label: 'Other' }
  ];

  // Handle form input changes
  const handleChange = (e) => {
    const { name, value } = e.target;
    setFormData(prev => ({ ...prev, [name]: value }));
    setError('');
  };

  // Handle field blur
  const handleBlur = (e) => {
    const { name } = e.target;
    setTouched(prev => ({ ...prev, [name]: true }));
  };

  // Validate email
  const validateEmail = (email) => {
    const re = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
    return re.test(email);
  };

  // Validate phone
  const validatePhone = (phone) => {
    const re = /^[\d\s\-\+\(\)]+$/;
    return re.test(phone) && phone.replace(/\D/g, '').length >= 10;
  };

  // Submit the access request
  const handleSubmit = async (e) => {
    e.preventDefault();
    setError('');
    setSuccess(false);

    // Mark all fields as touched
    setTouched({
      full_name: true,
      email: true,
      position: true,
      department: true,
      contact_number: true,
      reason: true
    });

    // Validation
    if (!formData.full_name.trim()) {
      setError('Please enter your full name');
      return;
    }

    if (!formData.email.trim()) {
      setError('Please enter your email address');
      return;
    }

    if (!validateEmail(formData.email)) {
      setError('Please enter a valid email address');
      return;
    }

    if (!formData.position.trim()) {
      setError('Please enter your position');
      return;
    }

    if (!formData.department) {
      setError('Please select your department');
      return;
    }

    if (!formData.contact_number.trim()) {
      setError('Please enter your contact number');
      return;
    }

    if (!validatePhone(formData.contact_number)) {
      setError('Please enter a valid contact number (at least 10 digits)');
      return;
    }

    if (!formData.reason.trim()) {
      setError('Please provide a reason for access');
      return;
    }

    if (formData.reason.trim().length < 10) {
      setError('Please provide a more detailed reason (at least 10 characters)');
      return;
    }

    setIsSubmitting(true);

    try {
      // Use the service function to create access request
      const result = await createAccessRequest({
        full_name: formData.full_name.trim(),
        email: formData.email.trim().toLowerCase(),
        position: formData.position.trim(),
        department: formData.department,
        contact_number: formData.contact_number.trim(),
        reason: formData.reason.trim()
      });

      if (!result.success) {
        throw new Error(result.error || 'Failed to submit access request');
      }

      // Show success message
      setSuccess(true);

      // Clear form
      setFormData({
        full_name: '',
        email: '',
        position: '',
        department: '',
        contact_number: '',
        reason: ''
      });
      setTouched({});

      // Redirect to landing page after 3 seconds
      setTimeout(() => {
        navigate('/landing');
      }, 3000);

    } catch (error) {
      console.error('Error submitting access request:', error);
      setError(error.message || 'Failed to submit access request. Please try again.');
    } finally {
      setIsSubmitting(false);
    }
  };

  // Get field error
  const getFieldError = (fieldName) => {
    if (!touched[fieldName]) return null;

    const value = formData[fieldName];

    switch (fieldName) {
      case 'email':
        if (!value) return 'Email is required';
        if (!validateEmail(value)) return 'Invalid email format';
        return null;
      case 'contact_number':
        if (!value) return 'Contact number is required';
        if (!validatePhone(value)) return 'Invalid phone number (at least 10 digits)';
        return null;
      case 'full_name':
        if (!value) return 'Full name is required';
        return null;
      case 'position':
        if (!value) return 'Position is required';
        return null;
      case 'department':
        if (!value) return 'Department is required';
        return null;
      case 'reason':
        if (!value) return 'Reason is required';
        if (value.length < 10) return 'Reason must be at least 10 characters';
        return null;
      default:
        return null;
    }
  };

  // Success screen
  if (success) {
    return (
      <div className="am-login min-h-screen flex items-center justify-center px-4 py-8" style={{ background: '#ffffff' }}>
        <div className="max-w-md w-full">
          <div className="mb-6 flex justify-center">
            <HotelWordmark className="block h-auto w-full max-w-xs" />
          </div>
          <div className="bg-white shadow-[0_24px_70px_-12px_rgba(0,0,0,0.22)] rounded-2xl p-8 text-center">
            <div className="w-16 h-16 rounded-full flex items-center justify-center mx-auto mb-4" style={{ background: '#FA243C' }}>
              <svg xmlns="http://www.w3.org/2000/svg" className="h-8 w-8 text-white" viewBox="0 0 20 20" fill="currentColor">
                <path fillRule="evenodd" d="M16.707 5.293a1 1 0 010 1.414l-8 8a1 1 0 01-1.414 0l-4-4a1 1 0 011.414-1.414L8 12.586l7.293-7.293a1 1 0 011.414 0z" clipRule="evenodd" />
              </svg>
            </div>
            <h1 className="text-gray-900 text-3xl mb-2" style={{ fontWeight: 700, letterSpacing: '-0.03em' }}>Request submitted</h1>
            <p className="text-gray-500 mb-6">
              A manager will review your request and get back to you shortly. You'll be redirected to the home page in a few seconds.
            </p>
            <Link
              to="/landing"
              className="w-full flex justify-center items-center py-3 px-4 rounded-lg text-white font-semibold transition-all transform hover:scale-105 shadow-lg"
              style={{ background: '#FA243C' }}
            >
              Back to Home
            </Link>
          </div>
          <Footer />
        </div>
      </div>
    );
  }

  return (
    <div className="am-login min-h-screen flex items-center justify-center px-4 py-8" style={{ background: '#ffffff' }}>
      <div className="max-w-md w-full">
        {/* Logo */}
        <div className="mb-6 flex justify-center">
          <HotelWordmark className="block h-auto w-full max-w-xs" />
        </div>

        {/* Title */}
        <div className="text-center mb-8">
          <h1 className="text-gray-900 text-4xl mb-2" style={{ fontWeight: 700, letterSpacing: '-0.03em' }}>
            Request access
          </h1>
          <p className="text-gray-500 text-lg">
            Yeguaa Hotel Management System
          </p>
        </div>

        {/* Error Message */}
        {error && (
          <div className="mb-6 p-4 bg-red-50 border-l-4 rounded-lg" style={{ borderColor: '#FA243C' }}>
            <div className="flex items-center text-red-700">
              <svg xmlns="http://www.w3.org/2000/svg" className="h-5 w-5 mr-2 flex-shrink-0" viewBox="0 0 20 20" fill="currentColor">
                <path fillRule="evenodd" d="M10 18a8 8 0 100-16 8 8 0 000 16zM8.707 7.293a1 1 0 00-1.414 1.414L8.586 10l-1.293 1.293a1 1 0 101.414 1.414L10 11.414l1.293 1.293a1 1 0 001.414-1.414L11.414 10l1.293-1.293a1 1 0 00-1.414-1.414L10 8.586 8.707 7.293z" clipRule="evenodd" />
              </svg>
              <p>{error}</p>
            </div>
          </div>
        )}

        {/* Form */}
        <div className="bg-white shadow-[0_24px_70px_-12px_rgba(0,0,0,0.22)] rounded-2xl p-8">
          <form onSubmit={handleSubmit} className="space-y-6">
            <Field name="full_name" label="Full Name" error={getFieldError('full_name')}>
              <input type="text" id="full_name" name="full_name" value={formData.full_name} onChange={handleChange} onBlur={handleBlur}
                className={inputClass} placeholder="John Doe" disabled={isSubmitting} />
            </Field>

            <Field name="email" label="Email Address" error={getFieldError('email')}>
              <input type="email" id="email" name="email" value={formData.email} onChange={handleChange} onBlur={handleBlur}
                className={inputClass} placeholder="you@example.com" disabled={isSubmitting} />
            </Field>

            <Field name="position" label="Position" error={getFieldError('position')}>
              <input type="text" id="position" name="position" value={formData.position} onChange={handleChange} onBlur={handleBlur}
                className={inputClass} placeholder="e.g., Front Desk Agent" disabled={isSubmitting} />
            </Field>

            <Field name="department" label="Department" error={getFieldError('department')}>
              <Select id="department" name="department" value={formData.department} onChange={handleChange} onBlur={handleBlur}
                className={inputClass} disabled={isSubmitting}>
                <option value="">Select a department</option>
                {departments.map(dept => (
                  <option key={dept.value} value={dept.value}>{dept.label}</option>
                ))}
              </Select>
            </Field>

            <Field name="contact_number" label="Contact Number" error={getFieldError('contact_number')}>
              <input type="tel" id="contact_number" name="contact_number" value={formData.contact_number} onChange={handleChange} onBlur={handleBlur}
                className={inputClass} placeholder="+233 24 123 4567" disabled={isSubmitting} />
            </Field>

            <Field name="reason" label="Reason for Access" error={getFieldError('reason')}>
              <textarea id="reason" name="reason" value={formData.reason} onChange={handleChange} onBlur={handleBlur} rows="4"
                className={`${inputClass} resize-none`} placeholder="Please explain why you need access to the system..." disabled={isSubmitting} />
            </Field>

            {/* Links */}
            <div className="flex items-center justify-between text-sm">
              <Link to="/landing" className="font-medium hover:underline" style={brand}>← Back to Home</Link>
              <Link to="/login" className="font-medium hover:underline" style={brand}>Sign in</Link>
            </div>

            {/* Submit Button */}
            <button
              type="submit"
              className="w-full flex justify-center items-center py-3 px-4 rounded-lg text-white font-semibold transition-all transform hover:scale-105 shadow-lg disabled:opacity-70 disabled:cursor-not-allowed disabled:transform-none"
              style={{ background: '#FA243C' }}
              disabled={isSubmitting}
            >
              {isSubmitting ? (
                <>
                  <svg className="animate-spin -ml-1 mr-3 h-5 w-5 text-white" xmlns="http://www.w3.org/2000/svg" fill="none" viewBox="0 0 24 24">
                    <circle className="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" strokeWidth="4"></circle>
                    <path className="opacity-75" fill="currentColor" d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"></path>
                  </svg>
                  Submitting...
                </>
              ) : (
                'Submit Request'
              )}
            </button>
          </form>

          <div className="mt-6 pt-2 text-center">
            <p className="text-sm text-gray-600">
              Already have an account?{' '}
              <Link to="/login" className="font-semibold hover:underline" style={brand}>Sign In</Link>
            </p>
          </div>
        </div>

        <Footer />
      </div>
    </div>
  );
};

export default RequestAccessPage;

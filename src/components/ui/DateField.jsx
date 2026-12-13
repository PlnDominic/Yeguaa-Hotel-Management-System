import React from 'react';
import DatePicker from 'react-datepicker';
import 'react-datepicker/dist/react-datepicker.css';
import { format, parse, isValid } from 'date-fns';

/**
 * Drop-in replacement for <input type="date"> and <input type="month"> that opens the app's Apple-style calendar.
 * Same props as the native input (value as 'yyyy-MM-dd' or 'yyyy-MM', onChange(e) with e.target.value / e.target.name,
 * min, max, name, id, className, placeholder, required, disabled, readOnly), so a form only changes the tag name.
 */
const WRAPPER_TOKEN = /^((sm|md|lg|xl):)?(w-|max-w-|min-w-|flex-|basis-|grow|shrink|col-span|self-|m[trblxy]?-)/;

const make = (mode) => {
  const isMonth = mode === 'month';
  const valueFormat = isMonth ? 'yyyy-MM' : 'yyyy-MM-dd';
  const toDate = (v) => {
    if (!v) return null;
    const d = parse(String(v).slice(0, valueFormat.length), valueFormat, new Date());
    return isValid(d) ? d : null;
  };
  const Field = ({ value, onChange, min, max, name, id, className = '', placeholder, required, disabled, readOnly, autoFocus, onBlur, onFocus, ...rest }) => {
    const tokens = String(className).split(/\s+/).filter(Boolean);
    const wrap = tokens.filter((t) => WRAPPER_TOKEN.test(t));
    if (!wrap.some((t) => /(^|:)w-|max-w-/.test(t))) wrap.push('w-full');
    return (
      <DatePicker
        selected={toDate(value)}
        onChange={(d) => {
          const out = d && isValid(d) ? format(d, valueFormat) : '';
          const target = { value: out, name, id, type: mode };
          onChange?.({ target, currentTarget: target, preventDefault() {}, stopPropagation() {}, persist() {} });
        }}
        minDate={toDate(min) || undefined}
        maxDate={toDate(max) || undefined}
        name={name}
        id={id}
        required={required}
        disabled={disabled}
        readOnly={readOnly}
        autoFocus={autoFocus}
        onBlur={onBlur}
        onFocus={onFocus}
        placeholderText={placeholder || (isMonth ? 'Choose a month' : 'Choose a date')}
        dateFormat={isMonth ? 'MMMM yyyy' : 'd MMM yyyy'}
        showMonthYearPicker={isMonth}
        showPopperArrow={false}
        popperProps={{ strategy: 'fixed' }}
        popperClassName="am-dp-popper"
        wrapperClassName={`am-date ${wrap.join(' ')}`}
        className={tokens.filter((t) => !WRAPPER_TOKEN.test(t)).join(' ')}
        autoComplete="off"
        aria-label={rest['aria-label']}
      />
    );
  };
  Field.displayName = isMonth ? 'MonthField' : 'DateField';
  return Field;
};

export const DateField = make('date');
export const MonthField = make('month');
export default DateField;

/** Drop-in for <input type="time">: value 'HH:mm', opens an Apple-style list of times (15-minute steps). */
export const TimeField = ({ value, onChange, min, max, name, id, className = '', placeholder, required, disabled, readOnly, autoFocus, onBlur, onFocus, step, ...rest }) => {
  const tokens = String(className).split(/\s+/).filter(Boolean);
  const wrap = tokens.filter((t) => WRAPPER_TOKEN.test(t));
  if (!wrap.some((t) => /(^|:)w-|max-w-/.test(t))) wrap.push('w-full');
  const toDate = (v) => {
    if (!v) return null;
    const d = parse(String(v).slice(0, 5), 'HH:mm', new Date());
    return isValid(d) ? d : null;
  };
  const stepMin = step && Number(step) >= 60 ? Math.round(Number(step) / 60) : 15;
  return (
    <DatePicker
      selected={toDate(value)}
      onChange={(d) => {
        const out = d && isValid(d) ? format(d, 'HH:mm') : '';
        const target = { value: out, name, id, type: 'time' };
        onChange?.({ target, currentTarget: target, preventDefault() {}, stopPropagation() {}, persist() {} });
      }}
      showTimeSelect
      showTimeSelectOnly
      timeIntervals={stepMin}
      timeCaption="Time"
      minTime={min ? toDate(min) || undefined : undefined}
      maxTime={max ? toDate(max) || undefined : undefined}
      name={name}
      id={id}
      required={required}
      disabled={disabled}
      readOnly={readOnly}
      autoFocus={autoFocus}
      onBlur={onBlur}
      onFocus={onFocus}
      placeholderText={placeholder || 'Choose a time'}
      dateFormat="HH:mm"
      timeFormat="HH:mm"
      showPopperArrow={false}
      popperProps={{ strategy: 'fixed' }}
      popperClassName="am-dp-popper"
      wrapperClassName={`am-date am-time ${wrap.join(' ')}`}
      className={tokens.filter((t) => !WRAPPER_TOKEN.test(t)).join(' ')}
      autoComplete="off"
      aria-label={rest['aria-label']}
    />
  );
};

import React, { useEffect, useState } from 'react';
import { motion, useReducedMotion } from 'framer-motion';
import { Cormorant_Garamond } from 'next/font/google';
import { HOTEL_NAME, HOTEL_WORDMARK } from '../lib/hotelBrand';

const serif = Cormorant_Garamond({ subsets: ['latin'], weight: ['300', '400', '500'], display: 'swap' });

const LINE = '#FA243C';
const EASE = [0.22, 1, 0.36, 1];

// Letter boundaries in /hotel-wordmark.png (1600 x 143), taken from the gaps between the red letter fills.
// "AT" in INTERNATIONAL overlaps, so it moves as one piece.
const WM_W = 1600;
const WM_H = 143;
const CUTS = [9, 93, 146, 221, 288, 362, 448, 491, 562, 623, 678, 749, 819, 942, 973, 1051, 1121, 1197, 1262, 1343, 1417, 1475, 1531, 1590];
const WORD_BREAK = 448; // between YEGUAA and INTERNATIONAL

// A run of the wordmark whose letters rise one by one from behind a baseline and settle into place.
const WordmarkLine = ({ from, to, still, startDelay = 0, className, style, alt }) => {
  const edges = CUTS.filter((x) => x >= from && x <= to);
  const span = to - from;
  return (
    <div
      role={alt ? 'img' : undefined}
      aria-label={alt || undefined}
      aria-hidden={alt ? undefined : true}
      className={`relative ${className || ''}`}
      style={{ aspectRatio: `${span} / ${WM_H}`, ...style }}
    >
      {edges.slice(0, -1).map((x0, i) => {
        const x1 = edges[i + 1];
        const w = x1 - x0;
        return (
          <div
            key={x0}
            className="absolute top-0 h-full"
            style={{ left: `${((x0 - from) / span) * 100}%`, width: `calc(${(w / span) * 100}% + 1px)`, clipPath: 'inset(-25% 0 0 0)' }}
          >
            <motion.img
              src={HOTEL_WORDMARK}
              alt=""
              draggable={false}
              className="block h-full max-w-none"
              style={{ width: `${(WM_W / w) * 100}%`, marginLeft: `${(-x0 / w) * 100}%` }}
              initial={still ? false : { y: '105%', opacity: 0 }}
              animate={{ y: '0%', opacity: 1 }}
              transition={{ type: 'spring', stiffness: 170, damping: 19, mass: 0.9, delay: startDelay + i * 0.055 }}
            />
          </div>
        );
      })}
    </div>
  );
};

// Phones: YEGUAA large over INTERNATIONAL HOTEL. Wider screens: one line.
// Max widths go in style, not max-w-* classes: a global modal rule in apple.css paints those as dark cards.
const Logo = ({ still }) => (
  <>
    <div className="flex flex-col items-center gap-3 sm:hidden">
      <WordmarkLine still={still} from={CUTS[0]} to={WORD_BREAK} alt={HOTEL_NAME} className="w-[80vw]" style={{ maxWidth: 420 }} startDelay={0.3} />
      <WordmarkLine still={still} from={WORD_BREAK} to={CUTS[CUTS.length - 1]} className="w-[90vw]" style={{ maxWidth: 480 }} startDelay={0.75} />
    </div>
    <WordmarkLine still={still} from={CUTS[0]} to={CUTS[CUTS.length - 1]} alt={HOTEL_NAME} className="hidden w-[86vw] sm:block" style={{ maxWidth: 720 }} startDelay={0.3} />
  </>
);

const SplashScreen = ({ onComplete }) => {
  const still = useReducedMotion();
  const [leaving, setLeaving] = useState(false);

  useEffect(() => {
    const fade = setTimeout(() => setLeaving(true), still ? 1400 : 3800);
    const done = setTimeout(() => { if (onComplete) onComplete(); }, still ? 1800 : 4500);
    return () => { clearTimeout(fade); clearTimeout(done); };
  }, [onComplete, still]);

  const rise = (delay) => ({
    initial: still ? false : { opacity: 0, y: 10 },
    animate: { opacity: 1, y: 0 },
    transition: { duration: 1, delay, ease: EASE },
  });

  return (
    <motion.div
      role="status"
      aria-label="Yeguaa International Hotel"
      initial={{ opacity: 1 }}
      animate={{ opacity: leaving ? 0 : 1 }}
      transition={{ duration: 0.8, ease: EASE }}
      className={`${serif.className} fixed inset-0 z-[9999] flex select-none items-center justify-center overflow-hidden px-6`}
      style={{ left: 0, right: 0, background: '#FFFFFF' }}
    >
      <div className="relative flex flex-col items-center text-center">
        <Logo still={still} />

        <div className="mt-5 flex items-center gap-4 sm:mt-6">
          <motion.span
            aria-hidden="true"
            className="h-px w-16 origin-right sm:w-28"
            style={{ background: `linear-gradient(90deg, transparent, ${LINE})` }}
            initial={still ? false : { scaleX: 0 }}
            animate={{ scaleX: 1 }}
            transition={{ duration: 1.2, delay: 1.65, ease: EASE }}
          />
          <motion.span
            aria-hidden="true"
            className="h-1.5 w-1.5"
            style={{ background: LINE, rotate: 45 }}
            initial={still ? false : { scale: 0 }}
            animate={{ scale: 1 }}
            transition={{ type: 'spring', stiffness: 260, damping: 14, delay: 1.55 }}
          />
          <motion.span
            aria-hidden="true"
            className="h-px w-16 origin-left sm:w-28"
            style={{ background: `linear-gradient(90deg, ${LINE}, transparent)` }}
            initial={still ? false : { scaleX: 0 }}
            animate={{ scaleX: 1 }}
            transition={{ duration: 1.2, delay: 1.65, ease: EASE }}
          />
        </div>

        <motion.p
          className="mt-8 text-[15px] italic sm:text-[17px]"
          style={{ color: '#3A3A3C' }}
          {...rise(2.0)}
        >
          Where every stay is a welcome home
        </motion.p>
      </div>

      <motion.p
        className="absolute bottom-10 left-0 right-0 pl-[0.3em] text-center font-sans text-[10px] uppercase tracking-[0.3em] sm:bottom-14"
        style={{ color: '#8E8E93' }}
        {...rise(2.3)}
      >
        Hotel Management System
      </motion.p>
    </motion.div>
  );
};

export default SplashScreen;

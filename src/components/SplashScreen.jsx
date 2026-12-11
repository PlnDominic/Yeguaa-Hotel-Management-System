import React, { useEffect, useState } from 'react';
import { motion, useReducedMotion } from 'framer-motion';
import { Cormorant_Garamond } from 'next/font/google';
import { HOTEL_NAME, HOTEL_WORDMARK } from '../lib/hotelBrand';

const serif = Cormorant_Garamond({ subsets: ['latin'], weight: ['300', '400', '500'], display: 'swap' });

const GOLD = '#D9B66F';
const EASE = [0.22, 1, 0.36, 1];

// Five gold stars that rise one after another above the logo.
const Stars = ({ still }) => (
  <svg viewBox="0 0 72 16" className="h-auto w-[78px] sm:w-[96px]" aria-hidden="true">
    <defs>
      <linearGradient id="splash-gold" x1="0" y1="0" x2="1" y2="1">
        <stop offset="0" stopColor="#8C6A2F" />
        <stop offset=".45" stopColor="#F3DCA0" />
        <stop offset="1" stopColor="#A9823F" />
      </linearGradient>
    </defs>
    {[0, 1, 2, 3, 4].map((i) => {
      const x = 12 + i * 12;
      const y = i === 2 ? 6 : i === 1 || i === 3 ? 8.5 : 11;
      return (
        <motion.path
          key={i}
          d={`M${x} ${y - 4}l1.18 2.6 2.82.3-2.11 1.9.6 2.78L${x} ${y + 2}l-2.49 1.42.6-2.78-2.11-1.9 2.82-.3z`}
          fill="url(#splash-gold)"
          initial={still ? false : { opacity: 0, y: 6 }}
          animate={{ opacity: 1, y: 0 }}
          transition={{ duration: 0.6, delay: 1.5 + i * 0.09, ease: EASE }}
        />
      );
    })}
  </svg>
);

// The hotel's own wordmark: wipes in from the left, sharpens, then a light sweeps across the letters.
const Logo = ({ still }) => (
  <div className="relative w-[86vw] max-w-[720px]">
    <motion.img
      src={HOTEL_WORDMARK}
      alt={HOTEL_NAME}
      width={1600}
      height={143}
      draggable={false}
      className="block h-auto w-full"
      initial={still ? false : { clipPath: 'inset(0 100% 0 0)', filter: 'blur(6px)', opacity: 0.4 }}
      animate={{ clipPath: 'inset(0 0% 0 0)', filter: 'blur(0px)', opacity: 1 }}
      transition={{ duration: 1.6, delay: 0.4, ease: EASE }}
    />
    {!still && (
      <motion.div
        aria-hidden="true"
        className="pointer-events-none absolute inset-0"
        style={{
          WebkitMaskImage: `url(${HOTEL_WORDMARK})`, maskImage: `url(${HOTEL_WORDMARK})`,
          WebkitMaskSize: '100% 100%', maskSize: '100% 100%',
          background: 'linear-gradient(100deg, transparent 35%, rgba(255,246,220,.85) 50%, transparent 65%)',
          backgroundSize: '250% 100%',
        }}
        initial={{ backgroundPosition: '120% 0' }}
        animate={{ backgroundPosition: '-20% 0' }}
        transition={{ duration: 1.6, delay: 2.0, ease: 'easeInOut' }}
      />
    )}
  </div>
);

const SplashScreen = ({ onComplete }) => {
  const still = useReducedMotion();
  const [leaving, setLeaving] = useState(false);

  useEffect(() => {
    const fade = setTimeout(() => setLeaving(true), still ? 1400 : 4000);
    const done = setTimeout(() => { if (onComplete) onComplete(); }, still ? 1800 : 4800);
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
      animate={leaving ? { opacity: 0, scale: 1.02 } : { opacity: 1, scale: 1 }}
      transition={{ duration: 0.8, ease: EASE }}
      className={`${serif.className} fixed inset-0 z-[9999] flex select-none items-center justify-center overflow-hidden px-6`}
      style={{ left: 0, right: 0, background: 'radial-gradient(120% 90% at 50% 40%, #1a0f0c 0%, #0b0706 55%, #050303 100%)' }}
    >
      {/* Warm candle-light glow that slowly breathes behind the crest */}
      <motion.div
        aria-hidden="true"
        className="pointer-events-none absolute left-1/2 top-[42%] h-[90vmin] w-[90vmin] rounded-full"
        style={{ x: '-50%', y: '-50%', background: 'radial-gradient(circle, rgba(217,182,111,.16) 0%, rgba(140,30,40,.10) 38%, transparent 70%)' }}
        initial={still ? false : { opacity: 0, scale: 0.8 }}
        animate={still ? { opacity: 1 } : { opacity: [0, 1, 0.75, 1], scale: [0.8, 1, 1.05, 1] }}
        transition={{ duration: 4, ease: 'easeInOut' }}
      />

      {/* Fine film grain for a printed, tactile finish */}
      <div
        aria-hidden="true"
        className="pointer-events-none absolute inset-0 opacity-[0.07] mix-blend-overlay"
        style={{ backgroundImage: "url(\"data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='160' height='160'><filter id='n'><feTurbulence type='fractalNoise' baseFrequency='.9' numOctaves='2' stitchTiles='stitch'/></filter><rect width='100%' height='100%' filter='url(%23n)'/></svg>\")" }}
      />

      {/* Thin gold frame inset from the screen edge */}
      <motion.div
        aria-hidden="true"
        className="pointer-events-none absolute inset-4 sm:inset-8"
        style={{ border: '1px solid rgba(217,182,111,.18)' }}
        initial={still ? false : { opacity: 0, scale: 1.03 }}
        animate={{ opacity: 1, scale: 1 }}
        transition={{ duration: 1.8, delay: 0.3, ease: EASE }}
      />

      <div className="relative flex flex-col items-center text-center">
        <Stars still={still} />
        <div className="mt-6 sm:mt-8"><Logo still={still} /></div>

        <div className="mt-5 flex items-center gap-4 sm:mt-6">
          <motion.span
            aria-hidden="true"
            className="h-px w-16 origin-right sm:w-28"
            style={{ background: `linear-gradient(90deg, transparent, ${GOLD})` }}
            initial={still ? false : { scaleX: 0 }}
            animate={{ scaleX: 1 }}
            transition={{ duration: 1.2, delay: 1.7, ease: EASE }}
          />
          <motion.span
            aria-hidden="true"
            className="h-1.5 w-1.5 rotate-45"
            style={{ background: GOLD }}
            {...rise(1.8)}
          />
          <motion.span
            aria-hidden="true"
            className="h-px w-16 origin-left sm:w-28"
            style={{ background: `linear-gradient(90deg, ${GOLD}, transparent)` }}
            initial={still ? false : { scaleX: 0 }}
            animate={{ scaleX: 1 }}
            transition={{ duration: 1.2, delay: 1.7, ease: EASE }}
          />
        </div>

        <motion.p
          className="mt-8 text-[15px] italic sm:text-[17px]"
          style={{ color: 'rgba(246,236,214,.55)' }}
          {...rise(2.3)}
        >
          Where every stay is a welcome home
        </motion.p>
      </div>

      <motion.p
        className="absolute bottom-10 left-0 right-0 pl-[0.3em] text-center font-sans text-[10px] uppercase tracking-[0.3em] sm:bottom-14"
        style={{ color: 'rgba(246,236,214,.35)' }}
        {...rise(2.6)}
      >
        Hotel Management System
      </motion.p>
    </motion.div>
  );
};

export default SplashScreen;

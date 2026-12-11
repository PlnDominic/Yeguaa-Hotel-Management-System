import React, { useEffect, useState } from 'react';
import { motion, useReducedMotion } from 'framer-motion';
import { Cormorant_Garamond } from 'next/font/google';

const serif = Cormorant_Garamond({ subsets: ['latin'], weight: ['300', '400', '500'], display: 'swap' });

const GOLD = '#D9B66F';
const GOLD_GRADIENT = 'linear-gradient(100deg, #8C6A2F 0%, #E9CF8E 28%, #FFF1C8 45%, #C9A25A 62%, #8C6A2F 100%)';
const EASE = [0.22, 1, 0.36, 1];
const NAME = 'YEGUAA';

const goldText = {
  backgroundImage: GOLD_GRADIENT,
  backgroundSize: '220% 100%',
  WebkitBackgroundClip: 'text',
  backgroundClip: 'text',
  color: 'transparent',
};

// Monogram crest: hairline rings draw themselves, five stars rise above, the "Y" settles in the centre.
const Crest = ({ still }) => (
  <svg viewBox="0 0 120 140" className="h-auto w-[104px] sm:w-[124px]" aria-hidden="true">
    <defs>
      <linearGradient id="splash-gold" x1="0" y1="0" x2="1" y2="1">
        <stop offset="0" stopColor="#8C6A2F" />
        <stop offset=".45" stopColor="#F3DCA0" />
        <stop offset="1" stopColor="#A9823F" />
      </linearGradient>
    </defs>
    {[0, 1, 2, 3, 4].map((i) => {
      const x = 36 + i * 12;
      const y = i === 2 ? 8 : i === 1 || i === 3 ? 11 : 15;
      return (
        <motion.path
          key={i}
          d={`M${x} ${y - 3.2}l.94 2.08 2.26.24-1.69 1.52.48 2.22L${x} ${y + 1.6}l-1.99 1.14.48-2.22-1.69-1.52 2.26-.24z`}
          fill="url(#splash-gold)"
          initial={still ? false : { opacity: 0, y: 6 }}
          animate={{ opacity: 1, y: 0 }}
          transition={{ duration: 0.6, delay: 1.25 + i * 0.08, ease: EASE }}
        />
      );
    })}
    <motion.circle
      cx="60" cy="80" r="50" fill="none" stroke="url(#splash-gold)" strokeWidth="1"
      initial={still ? false : { pathLength: 0, opacity: 0 }}
      animate={{ pathLength: 1, opacity: 1 }}
      transition={{ duration: 1.6, ease: EASE }}
    />
    <motion.circle
      cx="60" cy="80" r="44" fill="none" stroke="url(#splash-gold)" strokeWidth=".5" strokeOpacity=".7"
      initial={still ? false : { pathLength: 0, opacity: 0 }}
      animate={{ pathLength: 1, opacity: 1 }}
      transition={{ duration: 1.6, delay: 0.2, ease: EASE }}
    />
    <motion.text
      x="60" y="99" textAnchor="middle" fontSize="56" fontWeight="300"
      className={serif.className} fill="url(#splash-gold)"
      initial={still ? false : { opacity: 0, scale: 0.92 }}
      animate={{ opacity: 1, scale: 1 }}
      transition={{ duration: 1.2, delay: 0.7, ease: EASE }}
      style={{ transformOrigin: '60px 80px' }}
    >
      Y
    </motion.text>
  </svg>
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
        <Crest still={still} />

        <motion.div role="heading" aria-level={1}
          className="mt-7 pl-[0.42em] text-[46px] font-normal leading-none tracking-[0.42em] sm:mt-9 sm:text-[64px]"
          style={goldText}
          initial={still ? false : { opacity: 0, letterSpacing: '0.9em', backgroundPosition: '100% 0' }}
          animate={{ opacity: 1, letterSpacing: '0.42em', backgroundPosition: ['100% 0', '0% 0'] }}
          transition={{ opacity: { duration: 1.4, delay: 1.0 }, letterSpacing: { duration: 2, delay: 1.0, ease: EASE }, backgroundPosition: { duration: 2.4, delay: 1.6, ease: 'easeInOut' } }}
        >
          {NAME}
        </motion.div>

        <div className="mt-5 flex items-center gap-4 sm:mt-6">
          <motion.span
            aria-hidden="true"
            className="h-px w-10 origin-right sm:w-16"
            style={{ background: `linear-gradient(90deg, transparent, ${GOLD})` }}
            initial={still ? false : { scaleX: 0 }}
            animate={{ scaleX: 1 }}
            transition={{ duration: 1.2, delay: 1.7, ease: EASE }}
          />
          <motion.span
            className="pl-[0.38em] text-[11px] font-medium uppercase tracking-[0.38em] sm:text-[13px]"
            style={{ color: GOLD }}
            {...rise(1.8)}
          >
            International Hotel
          </motion.span>
          <motion.span
            aria-hidden="true"
            className="h-px w-10 origin-left sm:w-16"
            style={{ background: `linear-gradient(90deg, ${GOLD}, transparent)` }}
            initial={still ? false : { scaleX: 0 }}
            animate={{ scaleX: 1 }}
            transition={{ duration: 1.2, delay: 1.7, ease: EASE }}
          />
        </div>

        <motion.p
          className="mt-10 text-[15px] italic sm:text-[17px]"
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

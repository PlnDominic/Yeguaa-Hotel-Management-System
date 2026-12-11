import React, { useEffect, useState } from 'react';
import { motion, useReducedMotion } from 'framer-motion';
import { Cormorant_Garamond } from 'next/font/google';
import { HOTEL_NAME, HOTEL_WORDMARK } from '../lib/hotelBrand';

const serif = Cormorant_Garamond({ subsets: ['latin'], weight: ['300', '400', '500'], display: 'swap' });

const LINE = 'rgba(255,255,255,.85)';
const EASE = [0.22, 1, 0.36, 1];

// One piece of the hotel wordmark: wipes in from the left, sharpens, then a light sweeps across the letters.
const LogoPiece = ({ still, src, width, height, alt, className, style, delay = 0 }) => (
  <div className={`relative ${className}`} style={style}>
    <motion.img
      src={src}
      alt={alt}
      width={width}
      height={height}
      draggable={false}
      className="block h-auto w-full"
      initial={still ? false : { clipPath: 'inset(0 100% 0 0)', filter: 'blur(6px)', opacity: 0.4 }}
      animate={{ clipPath: 'inset(0 0% 0 0)', filter: 'blur(0px)', opacity: 1 }}
      transition={{ duration: 1.6, delay: 0.4 + delay, ease: EASE }}
    />
    {!still && (
      <motion.div
        aria-hidden="true"
        className="pointer-events-none absolute inset-0"
        style={{
          WebkitMaskImage: `url(${src})`, maskImage: `url(${src})`,
          WebkitMaskSize: '100% 100%', maskSize: '100% 100%',
          background: 'linear-gradient(100deg, transparent 35%, rgba(255,246,220,.85) 50%, transparent 65%)',
          backgroundSize: '250% 100%',
        }}
        initial={{ backgroundPosition: '120% 0' }}
        animate={{ backgroundPosition: '-20% 0' }}
        transition={{ duration: 1.6, delay: 2.0 + delay, ease: 'easeInOut' }}
      />
    )}
  </div>
);

// Phones: the wordmark stacks (YEGUAA large over INTERNATIONAL HOTEL) so it reads big on a narrow screen.
// Wider screens: the wordmark stays on one line.
// Max widths go in style, not max-w-* classes: a global modal rule in apple.css paints those as dark cards.
const Logo = ({ still }) => (
  <>
    <div className="flex flex-col items-center gap-3 sm:hidden">
      <LogoPiece still={still} src="/hotel-wordmark-top.png" width={441} height={143} alt={HOTEL_NAME} className="w-[80vw]" style={{ maxWidth: 420 }} />
      <LogoPiece still={still} src="/hotel-wordmark-bottom.png" width={1145} height={143} alt="" className="w-[90vw]" style={{ maxWidth: 480 }} delay={0.35} />
    </div>
    <LogoPiece still={still} src={HOTEL_WORDMARK} width={1600} height={143} alt={HOTEL_NAME} className="hidden w-[86vw] sm:block" style={{ maxWidth: 720 }} />
  </>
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
      style={{ left: 0, right: 0, background: 'radial-gradient(120% 90% at 50% 42%, #FF3B52 0%, #FA243C 45%, #D91530 100%)' }}
    >
      {/* Warm candle-light glow that slowly breathes behind the crest */}
      <motion.div
        aria-hidden="true"
        className="pointer-events-none absolute left-1/2 top-[42%] h-[90vmin] w-[90vmin] rounded-full"
        style={{ x: '-50%', y: '-50%', background: 'radial-gradient(circle, rgba(255,255,255,.22) 0%, rgba(255,255,255,.06) 40%, transparent 70%)' }}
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

      <div className="relative flex flex-col items-center text-center">
        <Logo still={still} />

        <div className="mt-5 flex items-center gap-4 sm:mt-6">
          <motion.span
            aria-hidden="true"
            className="h-px w-16 origin-right sm:w-28"
            style={{ background: `linear-gradient(90deg, transparent, ${LINE})` }}
            initial={still ? false : { scaleX: 0 }}
            animate={{ scaleX: 1 }}
            transition={{ duration: 1.2, delay: 1.7, ease: EASE }}
          />
          <motion.span
            aria-hidden="true"
            className="h-1.5 w-1.5 rotate-45"
            style={{ background: LINE }}
            {...rise(1.8)}
          />
          <motion.span
            aria-hidden="true"
            className="h-px w-16 origin-left sm:w-28"
            style={{ background: `linear-gradient(90deg, ${LINE}, transparent)` }}
            initial={still ? false : { scaleX: 0 }}
            animate={{ scaleX: 1 }}
            transition={{ duration: 1.2, delay: 1.7, ease: EASE }}
          />
        </div>

        <motion.p
          className="mt-8 text-[15px] italic sm:text-[17px]"
          style={{ color: 'rgba(255,255,255,.9)' }}
          {...rise(2.3)}
        >
          Where every stay is a welcome home
        </motion.p>
      </div>

      <motion.p
        className="absolute bottom-10 left-0 right-0 pl-[0.3em] text-center font-sans text-[10px] uppercase tracking-[0.3em] sm:bottom-14"
        style={{ color: 'rgba(255,255,255,.7)' }}
        {...rise(2.6)}
      >
        Hotel Management System
      </motion.p>
    </motion.div>
  );
};

export default SplashScreen;

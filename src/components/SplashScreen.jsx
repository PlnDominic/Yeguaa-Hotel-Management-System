import HotelWordmark from './HotelWordmark';
import React, { useState, useEffect } from 'react';
import { motion } from 'framer-motion';

const ARCH = '999px 999px 18px 18px';

// One moment: the courtyard arch opens, the name settles under it, then everything fades out.
const SplashScreen = ({ onComplete }) => {
  const [leaving, setLeaving] = useState(false);

  useEffect(() => {
    const fade = setTimeout(() => setLeaving(true), 2700);
    const done = setTimeout(() => { if (onComplete) onComplete(); }, 3300);
    return () => { clearTimeout(fade); clearTimeout(done); };
  }, [onComplete]);

  return (
    <motion.div
      initial={{ opacity: 1 }}
      animate={{ opacity: leaving ? 0 : 1 }}
      transition={{ duration: 0.6 }}
      className="fixed inset-0 z-[9999] flex flex-col items-center justify-center gap-8 overflow-hidden px-6"
      style={{ background: '#0a0204' }}
    >
      {/* Animated brand-red backdrop: breathing glow plus two drifting red lights */}
      <motion.div
        aria-hidden="true"
        className="pointer-events-none absolute inset-0"
        initial={{ opacity: 0 }}
        animate={{ opacity: 1, scale: [1, 1.12, 1] }}
        transition={{ opacity: { duration: 0.8 }, scale: { duration: 4, repeat: Infinity, ease: 'easeInOut' } }}
        style={{ background: 'radial-gradient(circle at 50% 42%, rgba(250,36,60,.55) 0%, rgba(188,15,39,.38) 32%, rgba(10,2,4,0) 68%)' }}
      />
      <motion.div
        aria-hidden="true"
        className="pointer-events-none absolute -left-1/4 -top-1/4 h-[70vmax] w-[70vmax] rounded-full"
        animate={{ x: ['0%', '25%', '0%'], y: ['0%', '18%', '0%'], opacity: [0.35, 0.6, 0.35] }}
        transition={{ duration: 7, repeat: Infinity, ease: 'easeInOut' }}
        style={{ background: 'radial-gradient(circle, rgba(250,36,60,.5), rgba(250,36,60,0) 65%)', filter: 'blur(40px)' }}
      />
      <motion.div
        aria-hidden="true"
        className="pointer-events-none absolute -bottom-1/3 -right-1/4 h-[65vmax] w-[65vmax] rounded-full"
        animate={{ x: ['0%', '-22%', '0%'], y: ['0%', '-16%', '0%'], opacity: [0.3, 0.55, 0.3] }}
        transition={{ duration: 8, repeat: Infinity, ease: 'easeInOut', delay: 0.6 }}
        style={{ background: 'radial-gradient(circle, rgba(156,16,38,.6), rgba(156,16,38,0) 65%)', filter: 'blur(40px)' }}
      />
      <motion.div
        className="relative z-10"
        animate={{ y: [0, -8, 0] }}
        transition={{ duration: 3.2, repeat: Infinity, ease: 'easeInOut', delay: 1.2 }}
      >
      <motion.div
        initial={{ clipPath: 'inset(45% 30% 45% 30% round 999px)', scale: 0.9 }}
        animate={{ clipPath: 'inset(-12px round 999px 999px 18px 18px)', scale: 1 }}
        transition={{ duration: 1.2, ease: [0.2, 0.8, 0.2, 1] }}
        style={{
          width: 'min(60vw, 15rem)',
          aspectRatio: '4 / 5',
          borderRadius: ARCH,
          background: 'url(/hotel-hero.webp) center 62% / cover no-repeat',
          boxShadow: '0 0 0 2px #E8B84A, 0 0 0 9px #000, 0 0 0 10px rgba(232,184,74,.45)',
        }}
        role="img"
        aria-label="Yeguaa Hotel courtyard"
      />
      </motion.div>

      <motion.div
        initial={{ opacity: 0, y: 14 }}
        animate={{ opacity: 1, y: 0 }}
        transition={{ duration: 0.7, delay: 1.0, ease: 'easeOut' }}
        className="relative z-10 w-full text-center"
      >
        <motion.div
          animate={{ y: [0, -6, 0], filter: ['drop-shadow(0 0 0px rgba(250,36,60,0))', 'drop-shadow(0 0 18px rgba(250,36,60,.75))', 'drop-shadow(0 0 0px rgba(250,36,60,0))'] }}
          transition={{ duration: 2.6, repeat: Infinity, ease: 'easeInOut', delay: 1.4 }}
        >
          <HotelWordmark className="mx-auto block h-auto w-[78vw] max-w-md" />
        </motion.div>
        <p className="mt-4 text-sm tracking-wide" style={{ color: 'rgba(246,236,214,.7)' }}>Hotel Management System</p>
      </motion.div>

      <motion.div
        initial={{ scaleX: 0 }}
        animate={{ scaleX: 1 }}
        transition={{ duration: 2.4, delay: 0.3, ease: 'linear' }}
        className="absolute bottom-0 left-0 h-[3px] w-full origin-left"
        style={{ background: '#E8B84A' }}
      />
    </motion.div>
  );
};

export default SplashScreen;

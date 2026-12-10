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
      style={{ background: 'radial-gradient(50rem 36rem at 50% 40%, rgba(250,36,60,.3), transparent 65%), #2a070d' }}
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
          boxShadow: '0 0 0 2px #E8B84A, 0 0 0 9px #2a070d, 0 0 0 10px rgba(232,184,74,.45)',
        }}
        role="img"
        aria-label="Yeguaa Hotel courtyard"
      />

      <motion.div
        initial={{ opacity: 0, y: 14 }}
        animate={{ opacity: 1, y: 0 }}
        transition={{ duration: 0.7, delay: 1.0, ease: 'easeOut' }}
        className="w-full text-center"
      >
        <HotelWordmark className="mx-auto block h-auto w-[78vw] max-w-md" />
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

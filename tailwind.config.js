/** @type {import('tailwindcss').Config} */
module.exports = {
  content: [
    "./src/**/*.{js,jsx,ts,tsx}",
    "./src/app/**/*.{js,jsx}"
  ],
  darkMode: 'class',
  theme: {
    extend: {
      colors: {
        // Blue/indigo are neutral greys so cards carry no tint; brand red lives in `orange-*` and solid buttons.
        blue: { 50:'#FAFAFA',100:'#F5F5F5',200:'#E5E5E5',300:'#D4D4D4',400:'#A3A3A3',500:'#737373',600:'#525252',700:'#3A3A3C',800:'#2C2C2E',900:'#1C1C1E',950:'#0A0A0A' },
        indigo: { 50:'#FAFAFA',100:'#F5F5F5',200:'#E5E5E5',300:'#D4D4D4',400:'#A3A3A3',500:'#737373',600:'#525252',700:'#3A3A3C',800:'#2C2C2E',900:'#1C1C1E',950:'#0A0A0A' },
        orange: {
          50: '#FFF1F3', 100: '#FFE0E4', 200: '#FFC6CE', 300: '#FF9DAA', 400: '#FF6478',
          500: '#FA243C', 600: '#E01530', 700: '#BC0F27', 800: '#9C1026', 900: '#831326', 950: '#48040F',
        },
        // Black + charcoal neutrals replace the blue-tinted gray/slate scales.
        gray: {
          50: '#FAFAFA', 100: '#F5F5F5', 200: '#E5E5E5', 300: '#D4D4D4', 400: '#A3A3A3',
          500: '#737373', 600: '#525252', 700: '#3A3A3C', 800: '#2C2C2E', 900: '#1C1C1E', 950: '#0A0A0A',
        },
        slate: {
          50: '#FAFAFA', 100: '#F5F5F5', 200: '#E5E5E5', 300: '#D4D4D4', 400: '#A3A3A3',
          500: '#737373', 600: '#525252', 700: '#3A3A3C', 800: '#2C2C2E', 900: '#1C1C1E', 950: '#0A0A0A',
        },
        primary: "var(--primary-color)",
        accent: "var(--accent-color)",
        'gray-dark': "var(--gray-dark)",
        'gray-light': "var(--gray-light)"
      },
      // Type scale (px, independent of the root size): 12 caption, 14 body, 16 subheading, 20 section, 24-28 page title
      fontSize: {
        xs: ['12px', '16px'], sm: ['14px', '20px'], base: ['14px', '20px'], lg: ['16px', '24px'],
        xl: ['20px', '28px'], '2xl': ['24px', '32px'], '3xl': ['28px', '36px'], '4xl': ['32px', '40px'],
        '5xl': ['40px', '1'], '6xl': ['48px', '1'],
      },
      maxWidth: {
        '7xl': '80rem',
      },
      spacing: {
        '128': '32rem',
      },
      borderRadius: {
        '4xl': '2rem',
      },
      boxShadow: {
        'custom': '0 0 30px rgba(0, 163, 255, 0.3)',
      }
    },
  },
  plugins: [
    function({ addVariant }) {
      // Add a custom variant for light mode
      addVariant('light', '.light &');
    },
  ],
}

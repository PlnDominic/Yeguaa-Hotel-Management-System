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
        // Brand red (#FA243C) replaces the old orange everywhere `orange-*` classes are used.
        orange: {
          50: '#FFF1F3', 100: '#FFE0E4', 200: '#FFC6CE', 300: '#FF9DAA', 400: '#FF6478',
          500: '#FA243C', 600: '#E01530', 700: '#BC0F27', 800: '#9C1026', 900: '#831326', 950: '#48040F',
        },
        primary: "var(--primary-color)",
        accent: "var(--accent-color)",
        'gray-dark': "var(--gray-dark)",
        'gray-light': "var(--gray-light)"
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

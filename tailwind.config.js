/** @type {import('tailwindcss').Config} */
export default {
  content: [
    "./app/javascript/frontend/**/*.{js,ts,jsx,tsx}",
    "./app/views/**/*.html.erb"
  ],
  theme: {
    extend: {
      colors: {
        brand: '#000537',
      },
      fontFamily: {
        sans: ['Inter', 'system-ui', 'sans-serif'],
      },
    },
  },
  plugins: [],
}

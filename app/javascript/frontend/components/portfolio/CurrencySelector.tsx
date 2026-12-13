import React, { useState, useRef, useEffect } from 'react';
import { useCurrency, DISPLAY_CURRENCIES } from '../../contexts/CurrencyContext';

const CurrencySelector: React.FC = () => {
  const { displayCurrency, setDisplayCurrency } = useCurrency();
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const handler = (e: MouseEvent) => {
      if (ref.current && !ref.current.contains(e.target as Node)) setOpen(false);
    };
    document.addEventListener('mousedown', handler);
    return () => document.removeEventListener('mousedown', handler);
  }, []);

  return (
    <div ref={ref} style={{ position: 'relative' }}>
      <button
        onClick={() => setOpen(o => !o)}
        className="d-flex align-items-center w-100 border-0 bg-transparent"
        style={{
          padding: '8px 12px',
          borderRadius: '8px',
          cursor: 'pointer',
          gap: '8px',
          transition: 'background-color 0.15s ease',
        }}
        onMouseEnter={e => (e.currentTarget.style.backgroundColor = '#fafafa')}
        onMouseLeave={e => (e.currentTarget.style.backgroundColor = 'transparent')}
      >
        <svg xmlns="http://www.w3.org/2000/svg" width="15" height="15" fill="currentColor" viewBox="0 0 16 16" style={{ color: '#a1a1aa', flexShrink: 0 }}>
          <path d="M4 10.781c.148 1.667 1.513 2.85 3.591 3.003V15h1.043v-1.216c2.27-.179 3.678-1.438 3.678-3.3 0-1.59-.947-2.51-2.956-3.028l-.722-.187V3.467c1.122.11 1.879.714 2.07 1.616h1.47c-.166-1.6-1.54-2.748-3.54-2.875V1H7.591v1.233c-1.939.23-3.27 1.472-3.27 3.156 0 1.454.966 2.483 2.661 2.917l.61.162v4.031c-1.149-.17-1.94-.8-2.131-1.718H4zm3.391-3.836c-1.043-.263-1.6-.825-1.6-1.616 0-.944.704-1.641 1.8-1.828v3.495l-.2-.051zm1.591 1.872c1.287.323 1.852.859 1.852 1.769 0 1.097-.826 1.828-2.2 1.939V8.73l.348.086z"/>
        </svg>
        <span style={{ fontSize: '0.85rem', fontWeight: 400, color: '#71717a', flex: 1, textAlign: 'left' }}>
          Currency
        </span>
        <span style={{
          fontSize: '0.65rem',
          fontWeight: 600,
          padding: '2px 6px',
          borderRadius: '999px',
          backgroundColor: '#000537',
          color: '#ffffff',
          letterSpacing: '0.04em',
        }}>
          {displayCurrency}
        </span>
      </button>

      {open && (
        <div style={{
          position: 'absolute',
          bottom: '100%',
          left: 8,
          right: 8,
          background: '#fff',
          border: '1px solid #e4e4e7',
          borderRadius: '8px',
          boxShadow: '0 4px 12px rgba(0,0,0,0.08)',
          overflow: 'hidden',
          zIndex: 100,
          marginBottom: 4,
        }}>
          {DISPLAY_CURRENCIES.map(c => (
            <button
              key={c}
              onClick={() => { setDisplayCurrency(c); setOpen(false); }}
              className="d-flex align-items-center w-100 border-0"
              style={{
                padding: '7px 12px',
                background: c === displayCurrency ? '#f4f4f5' : '#fff',
                cursor: 'pointer',
                fontSize: '0.82rem',
                color: c === displayCurrency ? '#000537' : '#52525b',
                fontWeight: c === displayCurrency ? 600 : 400,
                gap: '8px',
                transition: 'background 0.1s',
              }}
              onMouseEnter={e => { if (c !== displayCurrency) e.currentTarget.style.background = '#fafafa'; }}
              onMouseLeave={e => { if (c !== displayCurrency) e.currentTarget.style.background = '#fff'; }}
            >
              {c}
            </button>
          ))}
        </div>
      )}
    </div>
  );
};

export default CurrencySelector;

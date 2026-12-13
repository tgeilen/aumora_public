import React, { useEffect, useState } from 'react';
import { DEMO_BLOCKED_EVENT } from '../../services/api';

// Toast for requests the public demo refuses (editing, saving, too many
// requests): the server's message, shown for a few seconds.
const DemoNotice = () => {
  const [message, setMessage] = useState<string | null>(null);

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const onBlocked = (e: Event) => {
      setMessage((e as CustomEvent<string | undefined>).detail || 'Not available in the demo.');
      clearTimeout(timer);
      timer = setTimeout(() => setMessage(null), 5000);
    };
    window.addEventListener(DEMO_BLOCKED_EVENT, onBlocked);
    return () => { window.removeEventListener(DEMO_BLOCKED_EVENT, onBlocked); clearTimeout(timer); };
  }, []);

  if (!message) return null;
  return (
    <div role="status" style={{
      position: 'fixed', bottom: 24, left: '50%', transform: 'translateX(-50%)', zIndex: 1100,
      background: '#000537', color: '#fff', fontSize: '0.85rem', padding: '10px 16px', borderRadius: 10,
      boxShadow: '0 8px 24px rgba(0,0,0,0.15)', maxWidth: 'calc(100vw - 32px)',
    }}>
      {message}
    </div>
  );
};

export default DemoNotice;

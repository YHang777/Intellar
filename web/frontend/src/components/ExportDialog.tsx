import { useState } from 'react';
import { Modal } from './Modal';

export interface ExportOption {
  key: string;
  title: string;
  description: string;
}

interface Props {
  what: string;
  selectedCount: number;
  totalCount: number;
  options: ExportOption[];
  onClose: () => void;
  onExport: (scope: 'selected' | 'all', option: string) => Promise<void>;
}

export function ExportDialog({ what, selectedCount, totalCount, options, onClose, onExport }: Props) {
  const [scope, setScope] = useState<'selected' | 'all'>(selectedCount > 0 ? 'selected' : 'all');
  const [option, setOption] = useState(options[0]?.key ?? '');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const count = scope === 'selected' ? selectedCount : totalCount;

  async function run() {
    setBusy(true);
    setError('');
    try {
      await onExport(scope, option);
      onClose();
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not export.');
      setBusy(false);
    }
  }

  const tile = (active: boolean): React.CSSProperties => ({
    display: 'block',
    width: '100%',
    minWidth: 0,
    whiteSpace: 'normal',
    overflowWrap: 'anywhere',
    textAlign: 'left',
    padding: '10px 12px',
    marginBottom: 8,
    borderRadius: 8,
    cursor: 'pointer',
    background: active ? 'var(--accent-soft, #eef2ff)' : 'transparent',
    border: `1.5px solid ${active ? 'var(--accent, #4f46e5)' : 'var(--border, #d8dde5)'}`,
    color: 'inherit',
  });

  return (
    <Modal title={`Export ${what}`} onClose={() => { if (!busy) onClose(); }} width={520}>
      <p style={{ margin: '0 0 6px', fontWeight: 600 }}>1. Which records</p>
      <div style={{ display: 'flex', gap: 8, marginBottom: 14 }}>
        <button type="button" style={tile(scope === 'selected')} disabled={selectedCount === 0} onClick={() => setScope('selected')}>
          <strong>Selected</strong>
          <div style={{ fontSize: 12, opacity: 0.75 }}>{selectedCount ? `${selectedCount} ticked in the table` : 'Tick rows in the table first'}</div>
        </button>
        <button type="button" style={tile(scope === 'all')} onClick={() => setScope('all')}>
          <strong>All</strong>
          <div style={{ fontSize: 12, opacity: 0.75 }}>{totalCount} record{totalCount === 1 ? '' : 's'}</div>
        </button>
      </div>
      <p style={{ margin: '0 0 6px', fontWeight: 600 }}>2. Format</p>
      {options.map((o) => (
        <button key={o.key} type="button" style={tile(option === o.key)} onClick={() => setOption(o.key)}>
          <strong>{o.title}</strong>
          <div style={{ fontSize: 12, opacity: 0.75 }}>{o.description}</div>
        </button>
      ))}
      {error && <p role="alert" style={{ color: '#b42318' }}>{error}</p>}
      <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8, marginTop: 8 }}>
        <button className="btn btn-ghost" onClick={onClose} disabled={busy}>Cancel</button>
        <button className="btn btn-primary" onClick={() => void run()} disabled={busy || count === 0 || !option}>
          {busy ? 'Preparing…' : `Export ${count}`}
        </button>
      </div>
    </Modal>
  );
}

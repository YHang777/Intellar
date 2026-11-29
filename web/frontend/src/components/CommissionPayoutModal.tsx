import { useEffect, useRef, useState } from 'react';
import { loadStripe } from '@stripe/stripe-js/pure';
import type { Stripe, StripeCardElement } from '@stripe/stripe-js';
import { ordersApi } from '../api/api';
import { Modal } from './Modal';

interface Props {
  ids: string[];
  onClose: () => void;
  onReceived: (id: string, status: string) => void;
}

export function CommissionPayoutModal({ ids, onClose, onReceived }: Props) {
  const host = useRef<HTMLDivElement>(null);
  const stripe = useRef<Stripe | null>(null);
  const card = useRef<StripeCardElement | null>(null);
  const [amount, setAmount] = useState<number>();
  const [ready, setReady] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    let active = true;
    async function mount() {
      try {
        const preview = await ordersApi.previewPayout(ids);
        if (!active) return;
        setAmount(preview.amount);
        const sdk = await loadStripe(preview.publishableKey);
        if (!active) return;
        if (!sdk || !host.current) throw new Error('Could not load the secure Stripe card field.');
        stripe.current = sdk;
        const field = sdk.elements().create('card', { hidePostalCode: true });
        card.current = field;
        field.on('change', e => { setReady(e.complete); setError(e.error?.message || ''); });
        field.mount(host.current);
      } catch (e) {
        if (active) setError(e instanceof Error ? e.message : 'Could not prepare this payout.');
      }
    }
    void mount();
    return () => { active = false; card.current?.destroy(); card.current = null; };
  }, [ids]);

  async function receive() {
    if (!card.current || !stripe.current || busy) return;
    setBusy(true);
    setError('');
    try {
      const result = await stripe.current.createToken(card.current, {currency:'myr'});
      if (!result.token) throw new Error(result.error?.message || 'Check your test debit card details.');
      const payout = await ordersApi.receivePayout(ids, result.token.id);
      onReceived(payout.id, payout.status);
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not submit this payout.');
      setBusy(false);
    }
  }

  return <Modal title="Receive test commission" onClose={()=>{if (!busy) onClose();}}>
    {amount === undefined
      ? !error && <p>Checking selected commissions...</p>
      : <p>RM {(amount / 100).toFixed(2)} from {ids.length} {ids.length === 1 ? 'order' : 'orders'}</p>}
    <div hidden={amount === undefined}>
      <span>Receiving test debit card</span>
      <div ref={host} style={{padding:'14px 10px',margin:'8px 0',border:'1px solid #cbd5df',borderRadius:6}}/>
    </div>
    {error && <p role="alert">{error}</p>}
    <button className="btn btn-primary" disabled={!ready || busy} onClick={receive}>{busy ? 'Submitting...' : 'Send test payout'}</button>
  </Modal>;
}

// The pass swap (ADR-0010): RinkReports' server presents a one-time pass with its link secret and
// gets back who the person is and their level for the tile. Runs as anon through rink_pass_swap,
// which checks the secret, burns the pass and checks access again. Never logs a secret, a pass, a
// nonce or the answer.
import { createAnonClient } from '@/lib/supabase/anon';
import { swapAnswerSchema, type SwapAnswer, type SwapRequest } from './contract';

export type SwapResult =
  | { status: 'ok'; data: SwapAnswer }
  | { status: 'refused' }
  | { status: 'slow_down' }
  | { status: 'error' };

export async function swapRinkPass(secret: string, req: SwapRequest): Promise<SwapResult> {
  const { data, error, status } = await createAnonClient().rpc('rink_pass_swap', {
    p_link_id: req.rec_link_id,
    p_secret: secret,
    p_pass: req.pass,
    p_nonce: req.nonce,
  });
  if (error) {
    if (error.code === 'PT429' || status === 429) return { status: 'slow_down' };
    console.error('rink pass swap failed', error.code ?? '');
    return { status: 'error' };
  }
  if (data === null) return { status: 'refused' };
  const parsed = swapAnswerSchema.safeParse(data);
  if (!parsed.success) {
    console.error('rink pass swap answer was not in the expected shape');
    return { status: 'error' };
  }
  return { status: 'ok', data: parsed.data };
}

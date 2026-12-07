// Port of the checklist worker (run generation and the missed-run sweep). Production:
// ./supabase-ports.ts. Tests supply their own.
export interface ChecklistPort {
  /** generate_checklist_runs: makes runs due within the horizon; returns how many it wrote. */
  generateRuns(horizonHours: number): Promise<number>;
  /** mark_missed_checklist_runs: marks open runs past their due time as missed; returns how many. */
  markMissed(): Promise<number>;
}

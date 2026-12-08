'use client';

// When an incident draft is resumed, the witness rows it had. The parties editor starts with
// these rows; the form then fills them in. Holds no storage code: accident pages use the same
// parties editor and never read or write anything on the phone.
import { createContext } from 'react';

export const RestoredPartiesContext = createContext<number[] | null>(null);

// Which help cards a person sees: only the ones about screens they can reach, from the same
// access flags the menu uses (getStaffAccess and getAdminAccess). This only chooses what to show;
// every page still checks access itself.
import type { AdminAccess } from '@/experiences/admin/access';
import type { StaffAccess } from '@/experiences/employee/access';
import { HELP_CARDS, type HelpAudience, type HelpCard, type HelpNeed } from './cards';

export type HelpAccess = { staff: StaffAccess | null; admin: AdminAccess | null };

function meets(need: HelpNeed, { staff, admin }: HelpAccess): boolean {
  switch (need.kind) {
    case 'everyone':
      return true;
    case 'anyAdmin':
      return admin !== null && Object.values(admin).some(Boolean);
    case 'staff':
      return staff !== null && staff[need.flag] === true;
    case 'admin':
      return admin !== null && admin[need.flag] === true;
  }
}

/** True when the person can reach what the card is about (any one of its needs). */
export function canSeeCard(card: HelpCard, access: HelpAccess): boolean {
  return card.needs.some((n) => meets(n, access));
}

/** The cards this person sees, in the order they are written. */
export function visibleCards(
  access: HelpAccess,
  cards: readonly HelpCard[] = HELP_CARDS,
): HelpCard[] {
  return cards.filter((c) => canSeeCard(c, access));
}

export const AUDIENCE_TITLES: Record<HelpAudience, string> = {
  staff: 'For staff',
  manager: 'For managers',
};

/** "For staff" first, then "For managers"; a group with no cards is left out. */
export function groupByAudience(
  cards: readonly HelpCard[],
): { audience: HelpAudience; title: string; cards: HelpCard[] }[] {
  return (['staff', 'manager'] as const)
    .map((audience) => ({
      audience,
      title: AUDIENCE_TITLES[audience],
      cards: cards.filter((c) => c.audience === audience),
    }))
    .filter((g) => g.cards.length > 0);
}

/** The card with this slug if the person may see it, else null (the page answers 404). */
export function findVisibleCard(
  slug: string,
  access: HelpAccess,
  cards: readonly HelpCard[] = HELP_CARDS,
): HelpCard | null {
  const card = cards.find((c) => c.slug === slug);
  return card && canSeeCard(card, access) ? card : null;
}

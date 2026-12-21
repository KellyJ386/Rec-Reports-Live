// Public interface of the billing domain (customers, rate cards, invoices from bookings, manual
// payments, aging and season contracts). No card processing: no money moves.
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/billing may reach this domain. The scheduling domain never imports it and never
// names a billing table (src/lib/billing-wall.test.ts).
export * from './schemas';
export * from './logic';
export {
  activateContract,
  addInvoiceLine,
  archiveCustomer,
  archiveRateCard,
  attachContractBookings,
  billingAging,
  cancelContract,
  createInvoiceFromBookings,
  createManualInvoice,
  deleteDraftInvoice,
  generateContractInvoiceNow,
  getBookingCharge,
  getBookingInvoice,
  getContract,
  getCustomer,
  getInvoice,
  getSettings,
  invoiceDetail,
  issueInvoice,
  lastJobRuns,
  listContracts,
  listCustomers,
  listInvoiceLines,
  listInvoices,
  listPayments,
  listPaymentsSince,
  listRateCards,
  quoteBooking,
  recordPayment,
  removeInvoiceLine,
  reversePayment,
  saveContract,
  saveCustomer,
  saveRateCard,
  saveSettings,
  setBookingCustomer,
  setBookingPrice,
  setSeriesCustomer,
  uninvoicedBookings,
  updateInvoiceLine,
  updateInvoiceNotes,
  voidInvoice,
} from './service';
export type {
  AgingRow,
  BookingChargeRow,
  ContractRow,
  CustomerRow,
  InvoiceFilter,
  InvoiceLineRow,
  InvoiceRow,
  JobRunRow,
  PaymentRow,
  Quote,
  RateCardRow,
  SettingsRow,
  UninvoicedBooking,
} from './service';
export { runContractInvoices } from './job';
export { buildInvoicePdf } from './pdf';
export type { InvoicePdfInput } from './pdf';

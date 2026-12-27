// Public interface of the quick-setup domain (a new customer, and a location's starting set).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/quick-setup may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export * from './service';

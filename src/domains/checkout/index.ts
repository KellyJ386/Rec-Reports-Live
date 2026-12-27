// Public interface of the checkout domain (lending equipment and taking it back).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/checkout may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export * from './service';

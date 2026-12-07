// Public interface of the organizations domain.
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/organizations may reach this domain. Export service functions from here.
// Never import another domain's internal files, only its index. ESLint
// enforces this (see eslint.config.mjs).
export * from './schemas';
export {
  createLocation,
  emptyAttention,
  getAdminAttention,
  getLocation,
  getOrganization,
  getOrganizationSettings,
  getStaffingSwitches,
  listAllLocations,
  listDisabledModules,
  listLocations,
  setLocationArchived,
  setLocationModule,
  updateLocation,
  updateOrganization,
  updateOrganizationSettings,
  updateStaffingSwitches,
} from './service';
export type {
  AdminAttention,
  Location,
  OrganizationSettings,
  OrganizationSummary,
  StaffingSwitches,
} from './service';

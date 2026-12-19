// Pure, so it is unit tested. Sec-Fetch-Site says who started a request: a page of this site
// (same-origin), the person (none: a typed address or a bookmark), or another site.

/** Is this request one a page of this site made (or a person typing the address)? */
export function sameSiteFetch(fetchSite: string | null): boolean {
  return fetchSite === null || fetchSite === 'same-origin' || fetchSite === 'none';
}

/** Stricter, for the PDF downloads (each writes an audit row): the header must be there. */
export function sameSiteDownload(fetchSite: string | null): boolean {
  return fetchSite === 'same-origin' || fetchSite === 'none';
}

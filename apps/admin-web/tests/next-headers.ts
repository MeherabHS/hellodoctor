// Stands in for next/headers in tests; the test keeps the cookies.
export const cookies=async()=>(globalThis as Record<string,unknown>).testCookies;
export const headers=async()=>new Headers();

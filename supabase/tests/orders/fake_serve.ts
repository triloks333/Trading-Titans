// Collects each function's handler instead of opening a port.
export const handlers: ((r: Request) => Promise<Response>)[] = [];
export const serve = (h: (r: Request) => Promise<Response>) => { handlers.push(h); };

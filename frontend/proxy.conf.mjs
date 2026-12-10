// Dev-server proxy: requests to /api go to the ASP.NET Core API, so the browser
// sees a single origin and needs no CORS. The end-to-end tests start their own API
// on another port and point the proxy at it with API_PROXY_TARGET.
export default {
  '/api': {
    target: process.env['API_PROXY_TARGET'] ?? 'http://localhost:5023',
    secure: false,
  },
};

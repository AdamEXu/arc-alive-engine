chrome.webRequest.onBeforeRequest.addListener(
  details => details.url.includes('/arc-alive-mv2-blocked')
    ? {cancel: true}
    : {redirectUrl: new URL('/?mv2-redirected', details.url).href},
  {urls: ['*://*/arc-alive-mv2-blocked*', '*://*/arc-alive-mv2-redirect*']},
  ['blocking']);

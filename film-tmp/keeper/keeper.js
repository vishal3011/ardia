for (const name of ["autofillAddressEnabled", "autofillCreditCardEnabled"]) chrome.privacy.services[name].set({ value: false });

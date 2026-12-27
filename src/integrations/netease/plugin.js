// Native-backed MacTV integration module.
/** @type {MTVPlugin} */
const plugin = {
  handle(action, _input) {
    if (action === 'browse' || action === 'search') {
      return {items: []};
    }
    throw Error('Unsupported action: ' + action);
  },
};

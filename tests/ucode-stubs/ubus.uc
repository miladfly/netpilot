// Test stand-in for the ubus module: every call returns an empty object.
return { connect: () => ({ call: () => ({}) }) };

local k8s = import 'k8s-new.jsonnet';

local backendRefs = [{ name: 'api', port: 4000 }];

// The nested list is the same shape as all.jsonnet in a provisioning repository.
k8s.with_real_ip({
  apiVersion: 'v1',
  kind: 'List',
  items: [
    { apiVersion: 'v1', kind: 'Service', metadata: { name: 'api' }, spec: { ports: [{ port: 4000 }] } },
    {
      apiVersion: 'gateway.networking.k8s.io/v1',
      kind: 'HTTPRoute',
      metadata: { name: 'api' },
      spec: {
        rules: [
          { backendRefs: backendRefs },
          {
            backendRefs: backendRefs,
            filters: [
              {
                type: 'RequestHeaderModifier',
                requestHeaderModifier: {
                  set: [{ name: 'X-Test', value: '1' }, { name: 'x-real-ip', value: '1.1.1.1' }],
                  add: [{ name: 'X-Real-Ip', value: '1.1.1.1' }],
                  remove: ['X-Real-IP'],
                },
              },
              { type: 'ResponseHeaderModifier', responseHeaderModifier: { remove: ['Server'] } },
            ],
          },
          { filters: [{ type: 'RequestRedirect', requestRedirect: { scheme: 'https' } }] },
        ],
      },
    },
  ],
})

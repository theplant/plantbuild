local envoy_gw = import 'envoy-gw.libsonnet';
local gw_api = import 'gw-api.libsonnet';
local k = import 'k.libsonnet';

{
  local root = self,
  local ctn = k.core.v1.container,
  local deployment = k.apps.v1.deployment,

  pod_antiaffinity_for(name, neverColocated=false)::
    local affinityTerm = {
      labelSelector: {
        matchExpressions: [{
          key: 'app',
          operator: 'In',
          values: [name],
        }],
      },
      topologyKey: 'kubernetes.io/hostname',
    };
    if neverColocated then
      k.core.v1.podAntiAffinity.withRequiredDuringSchedulingIgnoredDuringExecution([affinityTerm])
    else
      k.core.v1.podAntiAffinity.withPreferredDuringSchedulingIgnoredDuringExecution([{ weight: 100, podAffinityTerm: affinityTerm }]),

  deployment(
    namespace='default',
    name,
    image='',
    envmap={},
    replicas=null,
    ports=4000,  // New parameter supporting multiple ports
    withoutProbe=false,
    probes={},
    neverColocated=false,
    requests={ cpu: '20m', memory: '50Mi' },
    limits={ memory: '100Mi' },
    maxSurge=1,
    strategy={},
    container={},
    terminationGracePeriodSeconds=30,
  )::
    local labels = { app: name };

    // Convert single port to ports array for backward compatibility
    local normalizedPorts = if std.type(ports) == 'array' && std.length(ports) > 0
    then ports
    else [{ name: 'app', containerPort: if std.type(ports) == 'number' then ports else 4000 }];

    // Default probe configuration
    local lp = ctn.livenessProbe;
    local rp = ctn.readinessProbe;
    local defaultProbe = if withoutProbe then {}
    else if std.objectHas(probes, 'livenessProbe') || std.objectHas(probes, 'readinessProbe') then probes
    else lp.tcpSocket.withPort(normalizedPorts[0].containerPort)
         + lp.withFailureThreshold(3)
         + lp.withInitialDelaySeconds(360)
         + lp.withPeriodSeconds(10)
         + lp.withSuccessThreshold(1)

         + rp.tcpSocket.withPort(normalizedPorts[0].containerPort)
         + rp.withFailureThreshold(80)
         + rp.withInitialDelaySeconds(5)
         + rp.withPeriodSeconds(5)
         + rp.withSuccessThreshold(1);

    k.apps.v1.deployment.new(
      name=name,
      replicas=replicas,
      containers=[
        ctn.new(name, image)
        + ctn.withImagePullPolicy('IfNotPresent')
        + ctn.withPorts(normalizedPorts)
        + ctn.resources.withLimits(limits)
        + ctn.resources.withRequests(requests)
        + (if !withoutProbe then { livenessProbe: defaultProbe.livenessProbe } else {})
        + (if !withoutProbe then { readinessProbe: defaultProbe.readinessProbe } else {})
        + ctn.withEnvMap(envmap)
        + container,
      ],
      podLabels=labels,
    )
    + deployment.metadata.withNamespace(namespace)
    + deployment.metadata.withLabels(labels)
    + (if std.length(strategy) > 0 then { spec+: { strategy: strategy } }
       else deployment.spec.strategy.withType('RollingUpdate')
            + deployment.spec.strategy.rollingUpdate.withMaxSurge(maxSurge)
            + deployment.spec.strategy.rollingUpdate.withMaxUnavailable(0))
    + (if std.length(std.toString(terminationGracePeriodSeconds)) > 0 then deployment.spec.template.spec.withTerminationGracePeriodSeconds(terminationGracePeriodSeconds) else {})
    + {
      spec+: {
        template+: {
          spec+: {
            affinity: {
              podAntiAffinity: root.pod_antiaffinity_for(name, neverColocated),
            },
          },
        },
      },
    },

  single_svc_ingress(
    namespace='default',
    name,
    port,
    host='',
    path='/',
    ingressTLSEnabled=false,
  )::
    local ingress = k.networking.v1.ingress;
    local rule = k.networking.v1.ingressRule;
    local httpIngressPath = k.networking.v1.httpIngressPath;

    local hosts = if std.type(host) == 'array' then host
    else if host != '' then [host]
    else [''];

    local rules = if std.length(hosts) > 0 && hosts[0] != '' then
      [
        rule.withHost(h) + rule.http.withPaths([
          httpIngressPath.withPath(path)
          + httpIngressPath.withPathType('Prefix')
          + httpIngressPath.backend.service.withName(name)
          + httpIngressPath.backend.service.port.withNumber(port),
        ])
        for h in hosts
      ]
    else
      [rule.http.withPaths([
        httpIngressPath.withPath(path)
        + httpIngressPath.withPathType('Prefix')
        + httpIngressPath.backend.service.withName(name)
        + httpIngressPath.backend.service.port.withNumber(port),
      ])];

    local tls = if ingressTLSEnabled && std.length(hosts) > 0 && hosts[0] != '' then
      [{ hosts: hosts, secretName: std.format('%s-tls', name) }]
    else
      [];

    ingress.new(name)
    + ingress.metadata.withNamespace(namespace)
    + ingress.spec.withIngressClassName('nginx')
    + ingress.spec.withRules(rules)
    + (if std.length(tls) > 0 then ingress.spec.withTls(tls) else {}),

  hpa_for(
    namespace,
    name,
    minReplicas,
    maxReplicas=null,
    targetCPUUtilizationPercentage=75,
    targetMemoryUtilizationPercentage=75,
    hpaMixin={},
  )::
    local hpa = k.autoscaling.v2.horizontalPodAutoscaler;
    local metric = k.autoscaling.v2.metricSpec;
    local cpuMetric = if targetCPUUtilizationPercentage != null then
      metric.withType('Resource')
      + metric.resource.withName('cpu')
      + metric.resource.target.withType('Utilization')
      + metric.resource.target.withAverageUtilization(targetCPUUtilizationPercentage);
    local memoryMetric = if targetMemoryUtilizationPercentage != null then
      metric.withType('Resource')
      + metric.resource.withName('memory')
      + metric.resource.target.withType('Utilization')
      + metric.resource.target.withAverageUtilization(targetMemoryUtilizationPercentage);
    hpa.new(name)
    + hpa.metadata.withNamespace(namespace)
    + hpa.spec.scaleTargetRef.withApiVersion('apps/v1')
    + hpa.spec.scaleTargetRef.withKind('Deployment')
    + hpa.spec.scaleTargetRef.withName(name)
    + hpa.spec.withMinReplicas(minReplicas)
    + hpa.spec.withMaxReplicas(if maxReplicas != null then maxReplicas else minReplicas * 2)
    + hpa.spec.withMetrics(
      std.filter(function(x) x != null, [cpuMetric, memoryMetric])
    )
    + hpaMixin,

  // serviceFor create service for a given deployment.
  service_for(deployment, ignored_labels=[], nameFormat='%(container)s-%(port)s')::
    local service = k.core.v1.service;
    local servicePort = k.core.v1.servicePort;
    local ports = [
      servicePort.newNamed(
        name=(nameFormat % { container: c.name, port: port.name }),
        port=port.containerPort,
        targetPort=port.containerPort
      ) +
      if std.objectHas(port, 'protocol')
      then servicePort.withProtocol(port.protocol)
      else {}
      for c in deployment.spec.template.spec.containers
      for port in (c + ctn.withPortsMixin([])).ports
    ];
    local labels = {
      [x]: deployment.spec.template.metadata.labels[x]
      for x in std.objectFields(deployment.spec.template.metadata.labels)
      if std.count(ignored_labels, x) == 0
    };

    service.new(
      deployment.metadata.name,  // name
      labels,  // selector
      ports,
    ) +
    service.mixin.metadata.withLabels({ name: deployment.metadata.name }),

  image_to_url(
    namespace='default',
    name,
    host='',
    path='/',
    envmap={},
    replicas=null,
    image='',
    port=80,
    withoutProbe=false,
    probes={},
    neverColocated=false,
    requests={ cpu: '20m', memory: '50Mi' },
    limits={ memory: '100Mi' },
    maxSurge=1,
    strategy={},
    terminationGracePeriodSeconds=30,
    ingressTLSEnabled=false,
    minReplicas=null,
    maxReplicas=null,
    targetCPUUtilizationPercentage=75,
    targetMemoryUtilizationPercentage=75,
    minAvailable=null,
    irsaArn='',
    container={},
    deploymentMixin={},
    serviceMixin={},
    ingressMixin={},
    irsaMixin={},
    hpaMixin={},
    pdbMixin={},
  )::
    local d = root.deployment(
                namespace=namespace,
                name=name,
                envmap=envmap,
                replicas=replicas,
                image=image,
                ports=port,
                withoutProbe=withoutProbe,
                probes=probes,
                neverColocated=neverColocated,
                requests=requests,
                limits=limits,
                maxSurge=maxSurge,
                strategy=strategy,
                terminationGracePeriodSeconds=terminationGracePeriodSeconds,
                container=container,
              )
              + (if irsaArn != '' then deployment.spec.template.spec.withServiceAccountName(name) else {})
              + deploymentMixin;

    local s = root.service_for(d)
              + k.core.v1.service.metadata.withNamespace(namespace)
              + serviceMixin;

    local selectedPort =
      if std.type(port) == 'array' then
        if std.filter(function(p) p.name == 'http', port) != [] then
          std.filter(function(p) p.name == 'http', port)[0].containerPort
        else
          port[0].containerPort
      else
        port;

    local i = root.single_svc_ingress(
      namespace=namespace,
      name=name,
      port=selectedPort,
      host=host,
      path=path,
      ingressTLSEnabled=ingressTLSEnabled,
    ) + ingressMixin;

    local items = [d, s, i];

    local withIRSA = if irsaArn != '' then
      items + [
        k.core.v1.serviceAccount.new(name)
        + k.core.v1.serviceAccount.metadata.withNamespace(namespace)
        + k.core.v1.serviceAccount.metadata.withName(name)
        + k.core.v1.serviceAccount.metadata.withAnnotations({ 'eks.amazonaws.com/role-arn': irsaArn })
        + irsaMixin,
      ]
    else
      items;

    local withHPA = if minReplicas != null then
      withIRSA + [root.hpa_for(
        namespace=namespace,
        name=name,
        minReplicas=minReplicas,
        maxReplicas=maxReplicas,
        targetCPUUtilizationPercentage=targetCPUUtilizationPercentage,
        targetMemoryUtilizationPercentage=targetMemoryUtilizationPercentage,
        hpaMixin=hpaMixin,
      )]
    else
      withIRSA;

    local pdb = k.policy.v1.podDisruptionBudget;
    local withPDB = if (replicas != null && replicas > 1) || minAvailable != null then
      withHPA + [
        pdb.new(name)
        + pdb.metadata.withNamespace(namespace)
        + pdb.spec.withMinAvailable(if minAvailable != null then minAvailable else 1)
        + pdb.spec.selector.withMatchLabels({ app: name })
        + pdbMixin,
      ]
    else
      withHPA;

    k.core.v1.list.new(withPDB),

  compression_for(name, namespace)::
    local backendTrafficPolicy = envoy_gw.gateway.v1alpha1.backendTrafficPolicy;
    backendTrafficPolicy.new(name + '-response-compression')
    + backendTrafficPolicy.metadata.withNamespace(namespace)
    + backendTrafficPolicy.spec.withTargetRefs(
      backendTrafficPolicy.spec.targetRefs.withGroup('gateway.networking.k8s.io')
      + backendTrafficPolicy.spec.targetRefs.withKind('Gateway')
      + backendTrafficPolicy.spec.targetRefs.withName(name)
    )
    + backendTrafficPolicy.spec.withCompressor([
      backendTrafficPolicy.spec.compressor.withType('Brotli')
      + backendTrafficPolicy.spec.compressor.withBrotli({})
      + backendTrafficPolicy.spec.compressor.withMinContentLength(1024),
      backendTrafficPolicy.spec.compressor.withType('Gzip')
      + backendTrafficPolicy.spec.compressor.withGzip({})
      + backendTrafficPolicy.spec.compressor.withMinContentLength(1024),
      backendTrafficPolicy.spec.compressor.withType('Zstd')
      + backendTrafficPolicy.spec.compressor.withZstd({})
      + backendTrafficPolicy.spec.compressor.withMinContentLength(1024),
    ]),

  // CloudFront sets the viewer IP as the rightmost X-Forwarded-For entry.
  // This policy makes Envoy use that entry as the client IP. Two modes:
  //
  //   trustedHops=null  Trust the peers in the CLOUDFRONT_ORIGIN_FACING
  //                     ranges. Use this mode when the origin is public.
  //                     hack/update-cloudfront-ips.sh generates the list.
  //   trustedHops=1     Trust the rightmost entry with no peer check.
  //                     Use this mode only when CloudFront is the only
  //                     possible peer: the NLB is internal and its
  //                     security group allows only the prefix list
  //                     com.amazonaws.global.cloudfront.origin-facing.
  //                     On a public origin, a client can connect
  //                     directly and send a false X-Forwarded-For.
  //
  // The policy name is the same in the two modes, so a change of mode
  // updates the policy in place.
  cf_ip_detection_for(name, namespace, trustedHops=null)::
    local clientTrafficPolicy = envoy_gw.gateway.v1alpha1.clientTrafficPolicy;
    local targetRefs = clientTrafficPolicy.spec.targetRefs;
    local xff = clientTrafficPolicy.spec.clientIPDetection.xForwardedFor;
    assert trustedHops == null || (std.isNumber(trustedHops) && trustedHops >= 1) :
           'trustedHops must be null or a number of 1 or more';
    clientTrafficPolicy.new(name + '-cloudfront-trusted-ips')
    + clientTrafficPolicy.metadata.withNamespace(namespace)
    + clientTrafficPolicy.spec.withTargetRefs(
      targetRefs.withGroup('gateway.networking.k8s.io')
      + targetRefs.withKind('Gateway')
      + targetRefs.withName(name)
    )
    + (if trustedHops == null then
         xff.withTrustedCIDRs(import 'cloudfront-origin-facing.json')
       else
         xff.withNumTrustedHops(trustedHops)),

  // Set X-Real-IP to the client IP on each request that an HTTPRoute sends to
  // a backend. The filter replaces the value that a client sends, so a backend
  // can trust the header. The header is correct only when Envoy finds the
  // client IP correctly, so read cf_ip_detection_for for a gateway that is
  // behind CloudFront.
  //
  // object is an HTTPRoute or a list of objects, for example all.jsonnet. Give
  // the complete list, so that a new route also gets the header. Objects of
  // other kinds do not change. A rule with no backendRefs, for example a
  // redirect, does not change.
  with_real_ip(object)::
    local header = { name: 'X-Real-IP', value: '%DOWNSTREAM_REMOTE_ADDRESS_WITHOUT_PORT%' };
    local isHeader(h) = std.asciiLower(h.name) == 'x-real-ip';
    local isModifier(f) = f.type == 'RequestHeaderModifier';
    // The Gateway API permits only one RequestHeaderModifier in a rule, so
    // merge the header into a filter that exists. Remove the header from the
    // other actions, because it must be in only one of them.
    local merge(f) = f {
      requestHeaderModifier+:
        local m = f.requestHeaderModifier;
        { set: [h for h in std.get(m, 'set', []) if !isHeader(h)] + [header] }
        + (if std.objectHas(m, 'add') then { add: [h for h in m.add if !isHeader(h)] } else {})
        + (if std.objectHas(m, 'remove') then { remove: [n for n in m.remove if std.asciiLower(n) != 'x-real-ip'] } else {}),
    };
    local withFilter(rule) =
      local filters = std.get(rule, 'filters', []);
      if std.length(std.get(rule, 'backendRefs', [])) == 0 then rule
      else if std.length(std.filter(isModifier, filters)) > 0 then
        rule { filters: [if isModifier(f) then merge(f) else f for f in filters] }
      else
        rule { filters: [{ type: 'RequestHeaderModifier', requestHeaderModifier: { set: [header] } }] + filters };
    if std.get(object, 'kind') == 'HTTPRoute' then
      object { spec+: { rules: [withFilter(r) for r in std.get(object.spec, 'rules', [])] } }
    else if std.isArray(std.get(object, 'items')) then
      object { items: [root.with_real_ip(o) for o in object.items] }
    else
      object,

  gateway_resources(
    namespace='default',
    name,
    hostname,
    tlsCertSecretName,
    gatewayClassName='eg',
    httpsAllowedNamespaces=[],
    // Add the ClientTrafficPolicy of cf_ip_detection_for. Set
    // cloudfrontTrustedHops to use the hop-count mode. Read the conditions
    // in cf_ip_detection_for before you set it.
    enableCloudfrontIPDetection=false,
    cloudfrontTrustedHops=null,
    clusterIssuer='letsencrypt-gateway',
    extraListeners=[],
    compression=true,
    enableHTTPListener=true,
    // Controls whether ListenerSets may attach to this Gateway (spec.allowedListeners).
    //   null            -> omit allowedListeners (API default: no ListenerSets allowed)
    //   'Same' / 'All'  -> allow ListenerSets from the same / all namespaces
    //   [ns, ...]       -> allow ListenerSets from the listed namespaces (Selector)
    allowedListenerSetNamespaces=null,
    gatewayMixin={},
  )::
    assert cloudfrontTrustedHops == null || enableCloudfrontIPDetection :
           'cloudfrontTrustedHops needs enableCloudfrontIPDetection=true';
    local gateway = gw_api.gateway.v1.gateway;
    local listeners = gateway.spec.listeners;
    local tls = listeners.tls;
    local httpRoute = gw_api.gateway.v1.httpRoute;
    local parentRefs = httpRoute.spec.parentRefs;
    local filters = httpRoute.spec.rules.filters;

    local httpsListener =
      listeners.withName('https')
      + listeners.withPort(443)
      + listeners.withProtocol('HTTPS')
      + listeners.withHostname(hostname)
      + (if std.length(httpsAllowedNamespaces) > 0 then
           listeners.allowedRoutes.namespaces.withFrom('Selector')
           + listeners.allowedRoutes.namespaces.selector.withMatchExpressions([{
             key: 'kubernetes.io/metadata.name',
             operator: 'In',
             values: httpsAllowedNamespaces,
           }])
         else
           listeners.allowedRoutes.namespaces.withFrom('Same'))
      + tls.withMode('Terminate')
      + tls.withCertificateRefs([
        tls.certificateRefs.withName(tlsCertSecretName)
        + tls.certificateRefs.withGroup('')
        + tls.certificateRefs.withKind('Secret'),
      ]);

    local allowedListeners =
      if allowedListenerSetNamespaces == null then {}
      else if std.type(allowedListenerSetNamespaces) == 'array' then
        gateway.spec.allowedListeners.namespaces.withFrom('Selector')
        + gateway.spec.allowedListeners.namespaces.selector.withMatchExpressions([{
          key: 'kubernetes.io/metadata.name',
          operator: 'In',
          values: allowedListenerSetNamespaces,
        }])
      else
        gateway.spec.allowedListeners.namespaces.withFrom(allowedListenerSetNamespaces);

    local gw =
      gateway.new(name)
      + gateway.metadata.withNamespace(namespace)
      + gateway.metadata.withAnnotations({ 'cert-manager.io/cluster-issuer': clusterIssuer })
      + gateway.spec.withGatewayClassName(gatewayClassName)
      + gateway.spec.withListeners(
        (if enableHTTPListener then [
           listeners.withName('http')
           + listeners.withPort(80)
           + listeners.withProtocol('HTTP')
           + listeners.allowedRoutes.namespaces.withFrom('Same'),
         ] else [])
        + [httpsListener]
        + extraListeners
      )
      + allowedListeners
      + gatewayMixin;

    local route =
      httpRoute.new(name + '-tls-redirect')
      + httpRoute.metadata.withNamespace(namespace)
      + httpRoute.spec.withParentRefs(
        parentRefs.withName(name)
        + parentRefs.withNamespace(namespace)
        + parentRefs.withSectionName('http')
      )
      + httpRoute.spec.withRules([
        httpRoute.spec.rules.withFilters([
          filters.withType('RequestRedirect')
          + filters.requestRedirect.withScheme('https')
          + filters.requestRedirect.withStatusCode(301),
        ]),
      ]);

    local items = [gw]
                  + (if enableHTTPListener then [route] else [])
                  + (if compression then [root.compression_for(name, namespace)] else [])
                  + (if enableCloudfrontIPDetection then [root.cf_ip_detection_for(name, namespace, cloudfrontTrustedHops)] else []);

    k.core.v1.list.new(items),
}

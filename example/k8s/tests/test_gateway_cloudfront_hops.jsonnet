local k8s = import 'k8s-new.jsonnet';

k8s.gateway_resources(
  name='api',
  hostname='api.example.com',
  tlsCertSecretName='api-tls',
  enableCloudfrontIPDetection=true,
  cloudfrontTrustedHops=1,
)

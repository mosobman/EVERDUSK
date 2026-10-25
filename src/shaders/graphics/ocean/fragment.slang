import "../../camera";

[[vk::binding(0,2)]] Sampler2D<float4>            InputColor   : register(t0, space2);
[[vk::binding(1,2)]] Sampler2D<float>             InputDepth   : register(t1, space2);
[[vk::binding(2,2)]] StructuredBuffer<CameraData> CameraBuffer : register(t2, space2);
[[vk::binding(3,2)]] StructuredBuffer<PlanetData> PlanetBuffer : register(t3, space2);

struct FSInput {
	float4 position : SV_Position;
	float2 uv : TEXCOORD0;
};

struct FSOutput {
    float4 colour     : SV_Target0;
    float  depthValue : SV_Target1;
    float  depth      : SV_Depth;
};

float3 view_ray(float2 uv, CameraData camera) {
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    return normalize(
        camera.CameraForward.xyz +
        camera.CameraRight.xyz * ndc.x * camera.ViewParams.x * camera.ViewParams.y +
        camera.CameraUp.xyz * ndc.y * camera.ViewParams.x
    );
}

bool sphere_hit(float3 origin, float3 direction, float3 center, float radius, out float hit) {
    float3 offset = origin - center;
    float b = dot(offset, direction);
    float c = dot(offset, offset) - radius * radius;
    float discriminant = b * b - c;
    if (discriminant < 0.0) {
        hit = 0.0;
        return false;
    }
    float root = sqrt(discriminant);
    float nearHit = -b - root;
    float farHit = -b + root;
    hit = nearHit > 0.0 ? nearHit : farHit;
    return hit > 0.0;
}

[shader("fragment")]
FSOutput main(FSInput input) {
    CameraData camera = CameraBuffer[0];
    float4 scene = InputColor.Sample(input.uv);
    float sceneDepth = InputDepth.SampleLevel(input.uv, 0.0);
    float3 ray = view_ray(input.uv, camera);
    
    float nearestHit = 3.402823e+38;
    uint hitPlanet = 0;
    bool found = false;

    for (uint i = 0; i < camera.PlanetCount; ++i) {
        PlanetData planet = PlanetBuffer[i];
        float hit;
        if (sphere_hit(camera.CameraPosition.xyz, ray, planet.positionRadius.xyz, planet.positionRadius.w + 8.0, hit) && hit < nearestHit) {
            nearestHit = hit;
            hitPlanet = i;
            found = true;
        }
    }

    FSOutput output;
    output.colour = scene;
    output.depthValue = sceneDepth;
    output.depth = sceneDepth;

    if (!found) return output;

    float3 hitPosition = camera.CameraPosition.xyz + ray * nearestHit;
    float sceneDistance = 3.402823e+38;
    float forward_cos = dot(ray, camera.CameraForward.xyz);

    if (sceneDepth > 0.0 && forward_cos > 1e-6) {
        sceneDistance = camera.ViewParams.z / (sceneDepth * forward_cos);
        if (nearestHit >= sceneDistance - 0.5) return output;
    }

    float4 clip = mul(camera.ViewProjectionMatrix, float4(hitPosition, 1.0));
    if (clip.w <= 0.0) return output;
    float oceanDepth = clamp(clip.z / clip.w, 0.0, 1.0);

    // --- SEBASTIAN LAGUE COLOURED DEPTH BLENDING ---
    float waterDepth = sceneDistance - nearestHit;
    
    float3 shoreColor = float3(0.025, 0.28, 0.32);  // Shallow tint
    float3 deepColor  = float3(0.008, 0.075, 0.12); // Dark depth tint
    float depthMultiplier = 0.1;                    // Controls absorption speed

    float depthAlpha = saturate(1.0 - exp(-waterDepth * depthMultiplier));
    float3 oceanColour = lerp(shoreColor, deepColor, depthAlpha);

    // --- SPECULAR REFLECTION ---
    float3 planetCenter = PlanetBuffer[hitPlanet].positionRadius.xyz;
    float3 surfaceNormal = normalize(hitPosition - planetCenter);
    
    float3 lightDirection = normalize(camera.LightPosition.xyz - hitPosition);
    float3 viewDirection = -ray;
    float3 halfDirection = normalize(lightDirection + viewDirection);
    
    // Blinn-Phong specular calculation
    float specularExponent = 128.0; // Higher = tighter, sharper highlight reflection
    float specularIntensity = 1.2;  // Controls overall sun glare strength
    float specular = pow(max(dot(surfaceNormal, halfDirection), 0.0), specularExponent);
    
    // Add bright warm sun reflection on top of our depth colors
    oceanColour += float3(1.0, 0.93, 0.85) * specular * specularIntensity;

    // Output final results
    output.colour = float4(oceanColour, 1.0);
    output.depthValue = oceanDepth;
    output.depth = oceanDepth;

    return output;
}

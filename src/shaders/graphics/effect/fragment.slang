[[vk::binding(0,2)]] Sampler2D<float4>            InputColor   : register(t0, space2);
[[vk::binding(1,2)]] Sampler2D<float>             InputDepth   : register(t1, space2);
[[vk::binding(2,2)]] StructuredBuffer<CameraData> CameraBuffer : register(t2, space2);
[[vk::binding(3,2)]] StructuredBuffer<PlanetData> PlanetBuffer : register(t3, space2);

import "../../buffers";
import "../../vfx/io";
import "./atmosphere";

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

bool is_underwater(float3 pos, float3 planetCenter, float oceanRadius) {
	return length(pos - planetCenter) < oceanRadius;
}

// Henyey-Greenstein Phase Function for forward light scattering
float henyey_greenstein(float cosAngle, float g) {
	float g2 = g * g;
	return (1.0 - g2) / (4.0 * 3.14159265 * pow(1.0 + g2 - 2.0 * g * cosAngle, 1.5));
}

// Simple procedural star field based on direction vector
float3 get_star_field(float3 rayDir) {
    // High frequency pseudo-random hash based on ray direction
    float noise1 = frac(sin(dot(floor(rayDir * +300.0), float3(12.9898, 78.233, 45.164).xyz)) * 43758.5453);
    float noiseR = frac(sin(dot(floor(rayDir * -300.0), float3(12.9898, 78.233, 45.164).xyz)) * 43758.5453);
    float noiseG = frac(sin(dot(floor(rayDir * +300.0), float3(12.9898, 78.233, 45.164).zxy)) * 43758.5453);
    float noiseB = frac(sin(dot(floor(rayDir * -300.0), float3(12.9898, 78.233, 45.164).zxy)) * 43758.5453);
    // Threshold to keep stars sparse and small
    float starIntensity = smoothstep(0.994, 1.0, noise1);
    return float3(noiseR, noiseG, noiseB) * starIntensity;
}

// Procedural sun disk using direction vector and light direction
float get_sun_disk(float3 rayDir, float3 lightDir) {
    float cosAngle = max(0.0, dot(rayDir, lightDir));
    // Hard sun disk mask with a soft edge glow
    float sunDisk = smoothstep(0.9992, 0.9998, cosAngle); 
    float sunGlow = pow(cosAngle, 1000.0) * 0.2;
    return (sunDisk + sunGlow) * 4.0; // Over-exposed sun intensity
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
		float oceanRadius = planet.positionRadius.w;
		if (sphere_hit(camera.CameraPosition.xyz, ray, planet.positionRadius.xyz, oceanRadius, hit)) {
			if (hit < nearestHit) {
				nearestHit = hit;
				hitPlanet = i;
				found = true;
			}
		}
	}

    float3 lightDir = normalize(camera.LightPosition.xyz - camera.CameraPosition.xyz);
	if (sceneDepth <= 0.0) {
        float3 backgroundSky = get_star_field(ray);
        backgroundSky += camera.LightColour.rgb * get_sun_disk(ray, lightDir);
        scene.rgb += backgroundSky;
    }

	FSOutput output;
	output.colour = scene;
	output.depthValue = sceneDepth;
	output.depth = sceneDepth;

	float3 finalColour = scene.rgb;
	float sceneDistance = 3.402823e+38;
	float forward_cos = dot(ray, camera.CameraForward.xyz);

	
	if (sceneDepth > 0.0 && forward_cos > 1e-6) {
		sceneDistance = camera.ViewParams.z / (sceneDepth * forward_cos);
	}

	float3 deepColor  = float3(0.008, 0.075, 0.12); 
	float3 shoreColor = float3(0.025, 0.28, 0.32);  
	float depthMultiplier = 0.0005;

	bool cameraSubmerged = false;
	float3 activePlanetCenter = float3(0.0);
	float activeOceanRadius = 0.0;

	if (camera.PlanetCount > 0) {
		activePlanetCenter = PlanetBuffer[hitPlanet].positionRadius.xyz;
		activeOceanRadius = PlanetBuffer[hitPlanet].positionRadius.w;
		cameraSubmerged = is_underwater(camera.CameraPosition.xyz, activePlanetCenter, activeOceanRadius);
	}

	if (cameraSubmerged) {
		// --- SCENARIO A: CAMERA IS UNDERWATER ---
		float fogDistance = sceneDistance;

		if (!found && sceneDepth <= 0.0) {
			float3 offset = camera.CameraPosition.xyz - activePlanetCenter;
			float b = dot(offset, ray);
			float c = dot(offset, offset) - activeOceanRadius * activeOceanRadius;
			float discriminant = b * b - c;
			if (discriminant >= 0.0) {
				fogDistance = -b + sqrt(discriminant); 
			}
		} 
		else if (found && nearestHit < sceneDistance) {
			fogDistance = nearestHit; 
		}

		// Baseline fog blend
		float fogFactor = saturate(1.0 - exp(-fogDistance * depthMultiplier));
		float3 localSubmergePoint = camera.CameraPosition.xyz + ray * (fogDistance * 0.5);
		float currentDepth = activeOceanRadius - length(localSubmergePoint - activePlanetCenter);
		float3 dynamicFogColor = lerp(shoreColor, deepColor, saturate(currentDepth * 0.05));
		finalColour = lerp(scene.rgb, dynamicFogColor, fogFactor);

		// --- VOLUMETRIC GOD RAYS (RAYMARCHING) ---
		float3 lightPos = camera.LightPosition.xyz;
		float3 lightColor = float3(1.0, 0.93, 0.85);
		
		// Setup raymarch constants
		const uint numSamples = 16; // Balance between performance and artifacting
		float stepLength = min(fogDistance, 40.0) / float(numSamples); // Clamp range to keep steps tight
		float3 raymarchAccum = float3(0.0);
		
		// Anisotropy factor (0.0 = uniform scatter, 0.9 = sharp sun beam ring)
		float g = 0.65; 

		// Basic interleaved gradient noise to break up banding artifacts
		float noise = frac(sin(dot(input.uv, float2(12.9898, 78.233))) * 43758.5453);
		float currentStepDist = stepLength * noise; 

		for (uint s = 0; s < numSamples; ++s) {
			float3 samplePos = camera.CameraPosition.xyz + ray * currentStepDist;
			
			// Light direction relative to this specific sample point
			float3 sampleToLight = normalize(lightPos - samplePos);
			float cosAngle = dot(ray, sampleToLight);
			
			// Check if light is reaching this point from above the ocean sphere
			float exitToLightDist;
			bool hitsSurface = sphere_hit(samplePos, sampleToLight, activePlanetCenter, activeOceanRadius, exitToLightDist);
			
			if (hitsSurface) {
				// Attenuate light intensity based on depth below the surface sphere
				float lightDepth = exitToLightDist; 
				float lightAttenuation = exp(-lightDepth * depthMultiplier * 1.5);
				
				// Apply Phase function to scale intensity based on look angle relative to sun
				float phase = henyey_greenstein(cosAngle, g);
				
				// Accumulate scattered light energy along the view path
				raymarchAccum += lightColor * lightAttenuation * phase * stepLength;
			}
			
			currentStepDist += stepLength;
		}
		
		// Scale global strength and add to the baseline fogged scene
		float godRayIntensity = 0.25;
		finalColour += raymarchAccum * godRayIntensity;

		output.colour = float4(finalColour, 1.0);
		return output;
	} 
	else {
		// --- SCENARIO B: CAMERA IS ABOVE WATER ---
		if (!found) return output;
		if (nearestHit >= sceneDistance - 0.5) return output;

		float3 hitPosition = camera.CameraPosition.xyz + ray * nearestHit;
		float4 clip = mul(camera.ViewProjectionMatrix, float4(hitPosition, 1.0));
		if (clip.w <= 0.0) return output;
		float oceanDepth = clamp(clip.z / clip.w, 0.0, 1.0);

		float waterDepth = sceneDistance - nearestHit;
		float depthAlpha = saturate(1.0 - exp(-waterDepth * depthMultiplier));
		float3 oceanColour = lerp(shoreColor, deepColor, depthAlpha);

		float3 surfaceNormal = normalize(hitPosition - activePlanetCenter);
		float3 lightDirection = normalize(camera.LightPosition.xyz - hitPosition);
		float3 viewDirection = -ray;
		float3 halfDirection = normalize(lightDirection + viewDirection);
		float NdotL = saturate(dot(surfaceNormal, lightDirection));
		oceanColour *= 0.20 + NdotL;
		
		float specularExponent = 128.0;
		float specularIntensity = 1.2;
		float specular = pow(max(dot(surfaceNormal, halfDirection), 0.0), specularExponent);
		
		oceanColour += float3(1.0, 0.93, 0.85) * camera.LightColour.rgb * specular * specularIntensity * NdotL;

		finalColour = lerp(scene.rgb, oceanColour, depthAlpha);

		output.colour = float4(finalColour, 1.0);
		output.depthValue = oceanDepth;
		output.depth = oceanDepth;

		return output;
	}
}

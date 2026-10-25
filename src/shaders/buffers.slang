
struct CameraData {
	float4x4 ModelMatrix;
	float4x4 ViewMatrix;
	float4x4 ProjectionMatrix;
	float4x4 InvModelMatrix;
	float4x4 InvViewMatrix;
	float4x4 InvProjectionMatrix;
	float4x4 ViewProjectionMatrix;
	float4x4 InvViewProjectionMatrix;
	float4x4 ModelViewProjectionMatrix;
	float4x4 InvModelViewProjectionMatrix;
	float4   CameraPosition;
	float4   LightPosition;
	float4   LightColour;
	float4   CameraForward;
	float4   CameraRight;
	float4   CameraUp;
	float4   ViewParams;
	uint     PlanetCount;
	uint3    _padding;
};

struct PlanetData {
	float4 positionRadius;
};

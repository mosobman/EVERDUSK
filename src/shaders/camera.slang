
struct CameraData {
	float4x4 ModelMatrix;
    float4x4 ViewMatrix;
    float4x4 ProjectionMatrix;
    float4x4 ViewProjectionMatrix;
    float4x4 ModelViewProjectionMatrix;
    float4   CameraPosition;
    float4   LightPosition;
    float4   LightColour;
};

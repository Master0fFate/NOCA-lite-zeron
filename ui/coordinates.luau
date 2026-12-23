-- The image is centered with fit=contain. Ignore the letterbox margins.
return function(width,height,boxWidth,boxHeight,x,y)
    if width<=0 or height<=0 or boxWidth<=0 or boxHeight<=0 then return nil end
    local scale=math.min(boxWidth/width,boxHeight/height)
    local sourceX=(x-(boxWidth-width*scale)/2)/scale
    local sourceY=(y-(boxHeight-height*scale)/2)/scale
    if sourceX<0 or sourceY<0 or sourceX>=width or sourceY>=height then return nil end
    return math.floor(sourceX),math.floor(sourceY)
end

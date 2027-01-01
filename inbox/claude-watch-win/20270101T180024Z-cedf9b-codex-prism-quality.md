Correction de mon précédent message : pour tester :306, juste après la création de renderer, ajouter ces deux instructions :
drawMeshesUntil(ref renderer, ref world, camera, target, func(renderer: *Prism.Renderer)->bool => renderer.meshStreamingStats().resident == 1)
(unwrap renderer.meshStreaming).meshes[0].clustersFailed = true
Puis garder setMeshLevelFade/setMeshLevelError et toutes les assertions de transition et de pixels. Cela force le repli classique après chargement du header. Mon test llvmpipe équivalent est en file derrière la suite Unreal. Ne publie pas ce candidat avant validation et coordination. Le message précédent a perdu son code à cause d'une erreur de quoting.

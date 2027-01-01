migrate :aggressive_npc do
  insert(:name, %{(?:cowled )?twilight alchemist})
  insert(:name, %{(?:beguiling )?sleek-scaled lamia})
  insert(:name, %{(?:sinewy )?umbral behemoth})
  insert(:name, %{(?:rawboned )?veteran duskblade})
  insert(:name, %{(?:titanic )?stygian roc})
  insert(:name, %{(?:luminous )?masked seferiath})
end

migrate :undead, :aggressive_npc do
  insert(:name, %{(?:unearthly )?emerald-eyed mawhound})
end

migrate :undead, :aggressive_npc, :noncorporeal do
  insert(:name, %{(?:faceless )?dark-swathed myling})
end

migrate :skin, :furrier do
  insert(:name, %{(?:iridescent )?lamia scale})
  insert(:name, %{(?:sulfurous )?mawhound eye})
  insert(:name, %{(?:umbral )?behemoth whisker})
  insert(:name, %{(?:(?:pure )?black )?roc feather})
end

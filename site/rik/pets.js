/* «Наш рік» — піксельні улюбленці. Ті самі 15 видів і кольори, що й у «Лапці в лапку»
 * (кольори c1/c2 узяті з lapka/shared/pet-render.js, щоб улюбленець із Лапки виглядав впізнавано).
 * Літери в спрайті: A — основний колір, B — другий, W — світле, E — очі, N — ніс, P — рожеве. */
window.RIK_PETS = (() => {
  const LIST = {
    cat:     { uk: "Котик",       colors: { ginger:["#F0A65A","#D9873A"], grey:["#A9AFB8","#7D848E"], black:["#3A3940","#232228"], white:["#F3EFE8","#D3CBBF"], cream:["#F2D3A6","#D9AE73"], tabby:["#A87A55","#6E4B32"], smoky:["#7E8FA3","#5B6A7D"], lilac:["#CDB9C9","#A08AA0"] } },
    dog:     { uk: "Песик",       colors: { beige:["#D8B48A","#A9805A"], brown:["#9C6B44","#6B4429"], black:["#3B3533","#1F1A19"], white:["#F2EEE8","#C9BEB0"], golden:["#E3A857","#B47B2E"], grey:["#A3A6AD","#73777F"], red:["#C8693A","#8F4422"], cream:["#F1DDBF","#CDB08A"] } },
    bunny:   { uk: "Кролик",      colors: { white:["#F4F1EC","#D8D0C4"], grey:["#B4B4BA","#8B8B93"], brown:["#B88A62","#8C6442"], black:["#433F46","#29262C"], cream:["#EFD9B8","#CDB08A"], lilac:["#D6C6DE","#A893B4"] } },
    hamster: { uk: "Хом’ячок",    colors: { gold:["#E8B46E","#C98E45"], grey:["#BDB6AE","#968E86"], white:["#F5F0E6","#D8CCB9"], brown:["#A8774F","#7E5536"], cinnamon:["#D9925A","#B06C38"] } },
    fox:     { uk: "Лисичка",     colors: { red:["#E7793B","#B95423"], arctic:["#ECEFF2","#B9C0C8"], silver:["#5A5760","#35333B"], fennec:["#E9C79A","#C9A06C"], golden:["#F0A04B","#C27626"] } },
    panda:   { uk: "Панда",       colors: { classic:["#F5F3EE","#2B2A30"], brown:["#F1E8DC","#6A4B3A"], pink:["#F8E6EC","#C76B8E"], mint:["#EEF6F1","#3E7C6A"] } },
    capy:    { uk: "Капібара",    colors: { classic:["#A8774F","#7E5536"], light:["#C9A07A","#A07A57"], dark:["#7E5838","#5A3D26"], golden:["#C99A5E","#9C7340"] } },
    giraffe: { uk: "Жирафик",     colors: { classic:["#F2C46B","#B26A33"], light:["#F6DDA2","#C58E52"], caramel:["#E3A456","#8E5226"], mint:["#D9EEDF","#6FA58A"] } },
    lion:    { uk: "Левик",       colors: { golden:["#EDB863","#B8742E"], sand:["#EFD3A0","#C9935A"], ginger:["#E99A55","#A9532A"], white:["#F4EEE4","#D2BFA2"] } },
    monkey:  { uk: "Мавпочка",    colors: { brown:["#A9764B","#6F4A2C"], caramel:["#C9925C","#8A5B33"], grey:["#9C9A97","#66625E"], golden:["#D9A55E","#9C6E2F"] } },
    snake:   { uk: "Змійка",      colors: { green:["#7DBE6E","#4E8B45"], mint:["#9ED8C3","#5FA48A"], yellow:["#EBCB5C","#B8952B"], purple:["#B59AD8","#7E63A8"] } },
    llama:   { uk: "Лама",        colors: { cream:["#F1E4CF","#CDB894"], white:["#F7F4EE","#D9D1C4"], brown:["#C49A6C","#8E6A43"], grey:["#C9C4BD","#948D85"] } },
    pig:     { uk: "Порося",      colors: { pink:["#F6C1C8","#E3909C"], peach:["#F7D2B8","#E0A47F"], grey:["#C9C2C4","#9A9194"], black:["#4A4144","#2C2628"] } },
    seal:    { uk: "Тюленятко",   colors: { white:["#F4F3F0","#CFCAC2"], grey:["#B9BEC4","#868C94"], dark:["#6F7680","#4B515A"], cream:["#EFE6D6","#C8B99E"] } },
    rat:     { uk: "Щур",         colors: { grey:["#BDB8B5","#8F8986"], white:["#F5F2ED","#D8D0C6"], beige:["#DCC5A8","#B49877"], black:["#4E484A","#2F2B2D"] } }
  };
  const ORDER = ["cat","dog","bunny","hamster","fox","panda","capy","giraffe","lion","monkey","snake","llama","pig","seal","rat"];
  const SPR = {
    cat:     [".A.....A.",".AA...AA.",".AAAAAAA.",".AEAAAEA.",".AAANAAA.","..AAAAA..",".AAWWWAA."],
    dog:     ["..AAAAA..",".BAAAAAB.","BBAEAEABB",".BAANAAB.","..AWWWA..",".AAAAAAA.",".AAAAAAA."],
    bunny:   ["..A...A..","..AP.PA..","..AP.PA..",".AAAAAAA.",".AEAAAEA.","..AANAA..",".AAWWWAA."],
    hamster: [".A.....A.",".AAAAAAA.","AAEAAAEAA","AAAANAAAA","AWWWWWWWA",".AWWWWWA."],
    fox:     ["A.......A","AA.....AA",".AAAAAAA.",".AEAAAEA.",".WWWNWWW.","..WWWWW..",".AAAAAAAW"],
    panda:   [".BB...BB.",".BAAAAAB.",".ABEABEA.","..AANAA..",".BBAAABB.",".BAAAAAB."],
    capy:    ["..A...A..",".AAAAAAA.","AAEAAAEAA","AAAAAAAAA",".AABBBAA.",".AAAAAAA.",".AAAAAAA."],
    giraffe: ["..B...B..","..A...A..",".AAAAAAA.",".AEAAAEA.","..AANAA..","...ABA...","..AABAA..",".ABAAABA."],
    lion:    [".BBBBBBB.","BBAAAAABB","BAEAAAEAB","BBAANAABB",".BBAAABB.",".AAAAAAA.",".AAAAAAA."],
    monkey:  ["..AAAAA..","AAAWWWAAA","A.WEWEW.A","..WWNWW..","...WWW...",".AAAAAAA.",".AAAAAAA."],
    snake:   ["...AAA...","..AEAEA..","..AAPAA..","...AA....",".AAAAAAA.","ABAAAAABA",".AAAAAAA."],
    llama:   ["..A...A..","..AA.AA..","..AAAAA..","..AEAEA..","..AANAA..","...AAA...",".AAAAAAA.",".AAAAAAA."],
    pig:     [".B.....B.",".BAAAAAB.",".AEAAAEA.",".AABBBAA.","..AAAAA..",".AAAAAAA.",".AAAAAAA."],
    seal:    ["..AAAAA..",".AEAAAEA.",".AAANAAA.","..AWWWA..",".AAAAAAA.","AAAAAAAAA","A.......A"],
    rat:     [".AA...AA.",".APA.APA.","..AAAAA..","..EAAAE..","...ANA...",".AAAAAAA.","..AAAAA.B"]
  };
  const LEGS = ["..A...A..", ".A.....A."];
  const NOLEGS = { snake: 1, seal: 1 };
  const colorsOf = (type, color) => { const d = LIST[type] || LIST.cat; return d.colors[color] || Object.values(d.colors)[0]; };
  /* pet: { type, c1, c2 } ; y — низ (лапи) */
  function draw(g, x, y, pet, fr){
    const rows = (SPR[pet.type] || SPR.cat).slice();
    if (!NOLEGS[pet.type]) rows.push(LEGS[fr ? 1 : 0]);
    const nose = pet.type === "pig" ? "#e3909c" : "#2b1d3a";
    const pal = { A: pet.c1, B: pet.c2, W: "#fff6e8", E: "#2b1d3a", N: nose, P: "#ff9fb0" };
    if (pet.type === "panda"){ pal.W = pet.c1; }
    const y0 = Math.round(y - rows.length), x0 = Math.round(x);
    g.fillStyle = "rgba(0,0,0,.25)"; g.fillRect(x0 + 1, y0 + rows.length, 7, 1);
    for (let r = 0; r < rows.length; r++) for (let c = 0; c < rows[r].length; c++){
      const ch = rows[r][c], col = pal[ch]; if (!col) continue;
      g.fillStyle = col; g.fillRect(x0 + c, y0 + r, 1, 1);
    }
  }
  return { LIST, ORDER, colorsOf, draw };
})();
